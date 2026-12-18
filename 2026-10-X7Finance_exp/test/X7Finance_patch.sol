// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {X7Exploit, IX7Pioneer} from "./X7Finance_exp.sol";

// Patch verification for the X7 Finance (X7Pioneer) reward-pool drain (Oct 2026).
//
// The fix (patch/fix.diff): claimRewards() sets `lastETHBalance = address(this).balance`
// in the same block that credits `address(this).balance - lastETHBalance` to
// totalRewards, so each inflow of ETH is counted once, even when the call pays nothing
// (claimRewards([])). The patched runtime in patch/runtime/<address>.hex is the patched
// source (patch/src/X7Pioneer.sol) compiled with the on-chain contract's exact compiler
// settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is the
// same code the EVM Playground runs in "Patched" mode.
//
// The attack is the PoC's own X7Exploit contract (imported from test/X7Finance_exp.sol):
// flash loan 26.96 WETH -> donate -> 799 x claimRewards([]) -> claimRewards([300]) -> repay.
//
// Run offline: _shared/run_poc.sh 2026-10-X7Finance_exp --match-path test/X7Finance_patch.sol -vv

contract X7FinancePatchTest is Test {
    IX7Pioneer constant PIONEER = IX7Pioneer(0x70000299Ee8910cCaCD97B1bB560E34F49c9e4f7);
    address constant REAL_OWNER = 0xC79352119A7cF6EFbFaBBD7e6b013B79687BaCf2; // owner of #300 at the fork block
    uint256 constant TOKEN_ID = 300;
    uint256 constant DONATION = 26_963_170_607_692_677_032; // the exploit's flash-loaned amount
    string constant PATCHED_RUNTIME = "patch/runtime/0x70000299ee8910ccacd97b1bb560e34f49c9e4f7.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 26_146_921);
        vm.label(address(PIONEER), "X7Pioneer");
    }

    function _applyPatch() internal {
        vm.etch(address(PIONEER), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Deploy the PoC's exploit and hand it token #300 the way the PoC does
    /// (a real transfer by its transfer-unlocked owner).
    function _deployExploit() internal returns (X7Exploit exploit) {
        exploit = new X7Exploit();
        vm.prank(REAL_OWNER);
        PIONEER.transferFrom(REAL_OWNER, address(exploit), TOKEN_ID);
        assertEq(PIONEER.ownerOf(TOKEN_ID), address(exploit));
    }

    function _empty() internal pure returns (uint256[] memory) {
        return new uint256[](0);
    }

    function _one(uint256 id) internal pure returns (uint256[] memory ids) {
        ids = new uint256[](1);
        ids[0] = id;
    }

    /// Control: on the original code the same attack drains the pool.
    function test_vulnerable_exploitDrainsRewardPool() public {
        X7Exploit exploit = _deployExploit();
        uint256 poolBefore = address(PIONEER).balance;
        exploit.attack();
        emit log_named_decimal_uint("vulnerable: X7Pioneer balance before", poolBefore, 18);
        emit log_named_decimal_uint("vulnerable: X7Pioneer balance after", address(PIONEER).balance, 18);
        emit log_named_decimal_uint("vulnerable: exploit profit (ETH)", address(exploit).balance, 18);
        assertApproxEqRel(address(exploit).balance, 6_780_267_629_238_261_775, 0.01e18, "profit ~6.78 ETH");
        assertLt(address(PIONEER).balance, 0.1 ether, "pool drained");
    }

    /// The patched contract: the same attack reverts and nothing changes.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        X7Exploit exploit = _deployExploit();
        uint256 poolBefore = address(PIONEER).balance;
        uint256 totalRewardsBefore = PIONEER.totalRewards();
        uint256 watermarkBefore = PIONEER.lastETHBalance();
        uint256 claimedBefore = PIONEER.rewardsClaimed(TOKEN_ID);

        // The final claim now pays #300 only its fair share (~0.042 ETH), so the exploit
        // cannot wrap the 26.98 WETH it owes Aave: WETH.deposit{value: owed}() fails with
        // no revert data and the whole flash-loan transaction unwinds.
        vm.expectRevert(bytes(""));
        exploit.attack();

        emit log_named_decimal_uint("patched: X7Pioneer balance before", poolBefore, 18);
        emit log_named_decimal_uint("patched: X7Pioneer balance after", address(PIONEER).balance, 18);
        emit log_named_decimal_uint("patched: exploit balance", address(exploit).balance, 18);
        assertEq(address(PIONEER).balance, poolBefore, "pool keeps its ETH");
        assertEq(PIONEER.totalRewards(), totalRewardsBefore, "totalRewards unchanged");
        assertEq(PIONEER.lastETHBalance(), watermarkBefore, "watermark unchanged");
        assertEq(PIONEER.rewardsClaimed(TOKEN_ID), claimedBefore, "nothing claimed");
        assertEq(address(exploit).balance, 0, "no profit");
    }

    /// The attack's core step with the attacker's own ETH (no flash loan to unwind):
    /// donate, 799 empty claims, then claim #300. On the patched code the donation is
    /// credited once and #300 receives only its 1/639 share of it, so the donor loses money.
    function test_patched_emptyClaimsDoNotInflateRewards() public {
        _applyPatch();
        uint256 totalRewardsBefore = PIONEER.totalRewards();
        uint256 supply = PIONEER.totalSupply();
        uint256 claimedBefore = PIONEER.rewardsClaimed(TOKEN_ID);

        vm.deal(REAL_OWNER, DONATION);
        vm.startPrank(REAL_OWNER);
        (bool ok,) = address(PIONEER).call{value: DONATION}("");
        assertTrue(ok);
        for (uint256 i = 0; i < 799; i++) {
            PIONEER.claimRewards(_empty());
        }
        assertEq(PIONEER.totalRewards(), totalRewardsBefore + DONATION, "donation credited exactly once");
        assertEq(PIONEER.lastETHBalance(), address(PIONEER).balance, "watermark tracks the balance");

        uint256 ownerBefore = REAL_OWNER.balance;
        PIONEER.claimRewards(_one(TOKEN_ID));
        vm.stopPrank();

        uint256 expected = (totalRewardsBefore + DONATION) / supply - claimedBefore;
        uint256 paid = REAL_OWNER.balance - ownerBefore;
        emit log_named_decimal_uint("patched: #300 paid after donation + 799 empty claims", paid, 18);
        assertEq(paid, expected, "fair 1/totalSupply share");
        assertLt(paid, 0.05 ether, "far below the 33.76 ETH the vulnerable code paid");
        assertEq(PIONEER.lastETHBalance(), address(PIONEER).balance, "watermark tracks the balance after payout");
    }

    /// Honest flow: new ETH arrives, a holder claims its share once, a repeat claim pays nothing,
    /// and later ETH is credited again.
    function test_patched_rewardsStillDistributed() public {
        _applyPatch();
        uint256 supply = PIONEER.totalSupply();

        // ETH that arrived since the last payout is still shared (here: 6.39 ETH sent to the contract).
        vm.deal(address(this), 6.39 ether);
        (bool ok,) = address(PIONEER).call{value: 6.39 ether}("");
        assertTrue(ok);

        uint256 totalBefore = PIONEER.totalRewards();
        uint256 claimed = PIONEER.rewardsClaimed(TOKEN_ID);
        uint256 expected = (totalBefore + 6.39 ether) / supply - claimed;

        uint256 before = REAL_OWNER.balance;
        vm.prank(REAL_OWNER);
        PIONEER.claimRewards(_one(TOKEN_ID));
        assertEq(REAL_OWNER.balance - before, expected, "holder receives its share");
        assertEq(PIONEER.totalRewards(), totalBefore + 6.39 ether, "inflow credited");
        assertEq(PIONEER.lastETHBalance(), address(PIONEER).balance, "watermark = balance");

        // Claiming again right away pays nothing.
        before = REAL_OWNER.balance;
        vm.prank(REAL_OWNER);
        PIONEER.claimRewards(_one(TOKEN_ID));
        assertEq(REAL_OWNER.balance, before, "no double claim");

        // A later inflow is credited and claimable again.
        vm.deal(address(this), 0.639 ether);
        (ok,) = address(PIONEER).call{value: 0.639 ether}("");
        assertTrue(ok);
        before = REAL_OWNER.balance;
        vm.prank(REAL_OWNER);
        PIONEER.claimRewards(_one(TOKEN_ID));
        assertApproxEqAbs(REAL_OWNER.balance - before, 0.639 ether / supply, 1, "share of the later inflow");
    }
}
