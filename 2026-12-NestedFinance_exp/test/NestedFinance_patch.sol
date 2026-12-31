// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
import {Exploit} from "./2026-12-NestedFinance.sol";

// Patch verification for the Nested Finance FeeSplitter drain (Polygon, 2026-12-19).
//
// The fix (patch/fix.diff): FeeSplitter.getAmountDue returns shares[account] - released[account]
// (0 when nothing is left) instead of (totalReleased + token.balanceOf(this)) * shares / totalShares
// - released. sendFees and sendFeesWithRoyalties mint one share per token unit they receive, so the
// share count already is the amount an account is owed; the contract's token balance is no longer
// read, and tokens transferred straight to the contract change no one's payout. One function body;
// no storage, interface or constructor change.
//
// patch/runtime/<address>.hex is the patched source compiled with the on-chain contract's exact
// settings (solc 0.8.11; the original source reproduces the deployed bytecode, so the patched
// runtime differs only by the fix, with the `weth` immutable carried over). crypto-training's
// scripts/build-poc-patch.mjs builds it, and it is the same code the EVM Playground runs in
// "Patched" mode. vm.etch replaces only the code, so the FeeSplitter's storage is preserved.
//
// Run offline: bash ../_shared/run-poc/run_poc.sh 2026-12-NestedFinance_exp -vv

interface IERC20 {
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function approve(address, uint256) external returns (bool);
}

interface IFeeSplitter {
    function totalShares(address token) external view returns (uint256);
    function totalReleased(address token) external view returns (uint256);
    function shares(address account, address token) external view returns (uint256);
    function released(address account, address token) external view returns (uint256);
    function getAmountDue(address account, address token) external view returns (uint256);
    function royaltiesWeight() external view returns (uint256);
    function totalWeights() external view returns (uint256);
    function sendFees(address token, uint256 amount) external;
    function sendFeesWithRoyalties(address royaltiesTarget, address token, uint256 amount) external;
    function releaseTokensNoETH(address[] calldata tokens) external;
}

contract NestedFinance_patch is Test {
    address constant ATTACKER = 0x1111111111111111111111111111111111111111; // Exploit's payee
    IERC20 constant USDC = IERC20(0x2791Bca1f2de4661ED88A30C99A7a9449Aa84174); // USDC.e
    IFeeSplitter constant SPLITTER = IFeeSplitter(0x449D088C9f184AF598fe72d26742A58A11c5200f);
    string constant PATCHED_RUNTIME = "patch/runtime/0x449d088c9f184af598fe72d26742a58a11c5200f.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8549", 99_344_964);
        vm.label(address(USDC), "USDC.e");
        vm.label(address(SPLITTER), "FeeSplitter");
        vm.label(0x794a61358D6845594F94dc1DB02A252b5b4814aD, "Aave V3 Pool");
        vm.label(ATTACKER, "Attacker");
    }

    function _applyPatch() internal {
        vm.etch(address(SPLITTER), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _usdc() internal pure returns (address[] memory tokens) {
        tokens = new address[](1);
        tokens[0] = address(USDC);
    }

    /// The FeeSplitter's only shareholder: shareholders[0], the first element of the array at slot 3.
    function _shareholder() internal view returns (address) {
        return address(uint160(uint256(vm.load(address(SPLITTER), keccak256(abi.encode(uint256(3)))))));
    }

    /// The attack's building block with the test's own capital: transfer `donation` straight to the
    /// FeeSplitter, pay `fee` naming a fresh `target` as the royalties target, and have the target
    /// release. Returns what the target was paid.
    function _donateFeeClaim(address target, uint256 donation, uint256 fee) internal returns (uint256 paid) {
        deal(address(USDC), address(this), donation + fee);
        if (donation != 0) USDC.transfer(address(SPLITTER), donation);
        USDC.approve(address(SPLITTER), fee);
        SPLITTER.sendFeesWithRoyalties(target, address(USDC), fee);
        vm.prank(target);
        SPLITTER.releaseTokensNoETH(_usdc());
        paid = USDC.balanceOf(target);
    }

    // ------------------------------------------------------------------
    // The Playground exploit (test/2026-12-NestedFinance.sol), unchanged
    // ------------------------------------------------------------------

    /// Control: on the original code the Playground exploit drains the FeeSplitter.
    function test_vulnerable_exploitDrainsFeeSplitter() public {
        uint256 splitterBefore = USDC.balanceOf(address(SPLITTER));
        uint256 attackerBefore = USDC.balanceOf(ATTACKER);

        Exploit exploit = new Exploit();
        exploit.run();

        uint256 gain = USDC.balanceOf(ATTACKER) - attackerBefore;
        uint256 splitterAfter = USDC.balanceOf(address(SPLITTER));
        emit log_named_decimal_uint("vulnerable: FeeSplitter USDC.e before", splitterBefore, 6);
        emit log_named_decimal_uint("vulnerable: FeeSplitter USDC.e after", splitterAfter, 6);
        emit log_named_decimal_uint("vulnerable: attacker USDC.e gain", gain, 6);
        assertEq(splitterBefore - splitterAfter, 11_871_449_356, "vulnerable: FeeSplitter drained");
        assertEq(gain, 11_291_830_236, "vulnerable: attacker profit");
    }

    /// Patched code: the same exploit reverts and the FeeSplitter keeps every token and share.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 splitterBefore = USDC.balanceOf(address(SPLITTER));
        uint256 attackerBefore = USDC.balanceOf(ATTACKER);
        uint256 sharesBefore = SPLITTER.totalShares(address(USDC));
        uint256 releasedBefore = SPLITTER.totalReleased(address(USDC));

        Exploit exploit = new Exploit();
        // Round 1 pays the fresh target only the shares its fee minted (half the fee), so the
        // attack contract cannot fund the fee of round 2 and USDC.e rejects the transferFrom.
        vm.expectRevert(bytes("ERC20: transfer amount exceeds balance"));
        exploit.run();

        emit log_named_decimal_uint("patched: FeeSplitter USDC.e after", USDC.balanceOf(address(SPLITTER)), 6);
        emit log_named_decimal_uint("patched: attacker USDC.e gain", USDC.balanceOf(ATTACKER) - attackerBefore, 6);
        assertEq(USDC.balanceOf(address(SPLITTER)), splitterBefore, "patched: FeeSplitter balance untouched");
        assertEq(USDC.balanceOf(ATTACKER), attackerBefore, "patched: attacker gains nothing");
        assertEq(USDC.balanceOf(address(exploit)), 0, "patched: nothing left in the attack contract");
        assertEq(SPLITTER.totalShares(address(USDC)), sharesBefore, "patched: share count untouched");
        assertEq(SPLITTER.totalReleased(address(USDC)), releasedBefore, "patched: nothing released");
    }

    // ------------------------------------------------------------------
    // The root cause, without the flash loan
    // ------------------------------------------------------------------

    /// A direct transfer no longer changes what a share pays. The same donate / fee / claim round
    /// (36 x totalShares transferred in, a fee of 1.5 x totalShares) is run on the original and on
    /// the patched code: the original pays the fresh target several times its fee, the patched code
    /// pays it exactly the shares the fee minted, the same as with no direct transfer at all, so
    /// the transferred tokens and the shareholders' balance stay in the contract.
    function test_patched_directTransferDoesNotInflatePayout() public {
        uint256 totalShares = SPLITTER.totalShares(address(USDC));
        uint256 donation = totalShares * 36;
        uint256 fee = totalShares * 15 / 10;
        uint256 minted = fee * SPLITTER.royaltiesWeight() / SPLITTER.totalWeights();
        uint256 splitterBefore = USDC.balanceOf(address(SPLITTER));

        uint256 snap = vm.snapshotState();
        uint256 paidVulnerable = _donateFeeClaim(makeAddr("target on original code"), donation, fee);
        emit log_named_decimal_uint("fee paid in", fee, 6);
        emit log_named_decimal_uint("shares minted to the target", minted, 6);
        emit log_named_decimal_uint("original: target paid after a direct transfer", paidVulnerable, 6);
        assertGt(paidVulnerable, fee, "original: the direct transfer inflates the payout above the fee");
        vm.revertToState(snap);

        _applyPatch();
        snap = vm.snapshotState();
        uint256 paidNoDonation = _donateFeeClaim(makeAddr("target without transfer"), 0, fee);
        vm.revertToState(snap);

        uint256 paidPatched = _donateFeeClaim(makeAddr("target on patched code"), donation, fee);
        emit log_named_decimal_uint("patched: target paid after a direct transfer", paidPatched, 6);
        emit log_named_decimal_uint("patched: target paid with no direct transfer", paidNoDonation, 6);
        assertEq(paidPatched, minted, "patched: the target is paid exactly its shares");
        assertEq(paidPatched, paidNoDonation, "patched: the direct transfer changes nothing");
        assertEq(
            USDC.balanceOf(address(SPLITTER)),
            splitterBefore + donation + fee - minted,
            "patched: the transferred tokens and the earlier fees stay in the FeeSplitter"
        );
    }

    // ------------------------------------------------------------------
    // Functionality on the patched code
    // ------------------------------------------------------------------

    /// Honest fee flow on the patched contract: a payer sends a fee with royalties and a fee without,
    /// the shares are split by weight as before, the royalties target releases exactly its share
    /// once, a second release has nothing due, and a later fee becomes claimable again.
    function test_patched_feesAndRoyaltiesStillWork() public {
        _applyPatch();
        address creator = makeAddr("creator");
        address shareholder = _shareholder();
        uint256 splitterBefore = USDC.balanceOf(address(SPLITTER));
        uint256 totalSharesBefore = SPLITTER.totalShares(address(USDC));
        uint256 totalReleasedBefore = SPLITTER.totalReleased(address(USDC));
        uint256 shareholderSharesBefore = SPLITTER.shares(shareholder, address(USDC));
        uint256 shareholderDueBefore = SPLITTER.getAmountDue(shareholder, address(USDC));

        deal(address(USDC), address(this), 3_500e6);
        USDC.approve(address(SPLITTER), 3_500e6);

        // 2,000 USDC.e with royalties: weights 20 (shareholder) / 20 (royalties) of 40.
        SPLITTER.sendFeesWithRoyalties(creator, address(USDC), 2_000e6);
        assertEq(SPLITTER.shares(creator, address(USDC)), 1_000e6, "creator gets the royalties half");
        assertEq(SPLITTER.getAmountDue(creator, address(USDC)), 1_000e6, "creator is owed its shares");

        // 1,000 USDC.e without royalties: all of it goes to the shareholder.
        SPLITTER.sendFees(address(USDC), 1_000e6);
        assertEq(
            SPLITTER.shares(shareholder, address(USDC)) - shareholderSharesBefore, 2_000e6, "shareholder shares grow"
        );
        assertEq(
            SPLITTER.getAmountDue(shareholder, address(USDC)) - shareholderDueBefore,
            2_000e6,
            "shareholder is owed the new fees"
        );
        assertEq(SPLITTER.totalShares(address(USDC)) - totalSharesBefore, 3_000e6, "one share per unit received");

        // The creator releases once and gets exactly its share.
        vm.prank(creator);
        SPLITTER.releaseTokensNoETH(_usdc());
        assertEq(USDC.balanceOf(creator), 1_000e6, "creator paid 1,000 USDC.e");
        assertEq(SPLITTER.released(creator, address(USDC)), 1_000e6, "released recorded");
        assertEq(SPLITTER.totalReleased(address(USDC)) - totalReleasedBefore, 1_000e6, "totalReleased recorded");
        assertEq(SPLITTER.getAmountDue(creator, address(USDC)), 0, "nothing left to release");

        // A second release has nothing due.
        vm.prank(creator);
        vm.expectRevert(bytes("FS: NO_PAYMENT_DUE"));
        SPLITTER.releaseTokensNoETH(_usdc());

        // A later fee is claimable again.
        SPLITTER.sendFeesWithRoyalties(creator, address(USDC), 500e6);
        assertEq(SPLITTER.getAmountDue(creator, address(USDC)), 250e6, "new royalties accrue");
        vm.prank(creator);
        SPLITTER.releaseTokensNoETH(_usdc());
        assertEq(USDC.balanceOf(creator), 1_250e6, "creator paid 1,250 USDC.e in total");

        emit log_named_decimal_uint("patched: creator paid", USDC.balanceOf(creator), 6);
        emit log_named_decimal_uint(
            "patched: shareholder newly owed", SPLITTER.getAmountDue(shareholder, address(USDC)) - shareholderDueBefore, 6
        );
        assertEq(
            USDC.balanceOf(address(SPLITTER)), splitterBefore + 3_500e6 - 1_250e6, "FeeSplitter holds the unclaimed fees"
        );
    }
}
