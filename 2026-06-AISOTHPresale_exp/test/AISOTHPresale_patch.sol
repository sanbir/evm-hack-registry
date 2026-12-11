// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

// The PoC's own attack contract (AISOTHPresaleExploit) and constants, reused unchanged.
import "./AISOTHPresale_exp.sol";

// Patch verification for the AISOTH Presale (BSC, June 2026).
//
// The fix (patch/fix.diff): Presale.buy() starts with `require(!claimEnabled, "sale closed")`,
// so the fixed-price sale closes once claims open. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/Presale.sol) compiled with the
// on-chain contract's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-06-AISOTHPresale_exp --match-path test/AISOTHPresale_patch.sol -vv

interface IPresaleView {
    function owner() external view returns (address);
    function paused() external view returns (bool);
    function claimEnabled() external view returns (bool);
    function price() external view returns (uint256);
    function contributed(address user) external view returns (uint256);
    function expectedTokens(address user) external view returns (uint256);
    function hasClaimed(address user) external view returns (bool);
    function buy(uint256 amount) external;
    function claim() external;
    function enableClaim() external;
}

contract AISOTHPresalePatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x796c5e8ca10010654dafaef096bd1f4a7ad87672.hex";
    address constant AIS_USDT_PAIR = 0x9efB2E8BA06eB5981034f6e01350af041983e763;
    // Presale storage slot 7 packs `keeper` (bytes 0-19), `paused` (byte 20) and `claimEnabled` (byte 21).
    // The fork state already holds code at this test contract's first CREATE address (the
    // original PoC's exploit), so the exploit is deployed with CREATE2 instead.
    bytes32 constant SALT = keccak256("AISOTHPresale_patch");
    bytes32 constant FLAGS_SLOT = bytes32(uint256(7));

    IPresaleView constant presale = IPresaleView(PRESALE);
    IERC20 constant usdt = IERC20(USDT_TOKEN);
    IERC20 constant ais = IERC20(AIS);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 102_408_283);
        vm.label(PRESALE, "AISOTH Presale");
        vm.label(AIS, "AISOTH");
        vm.label(USDT_TOKEN, "USDT");
        vm.label(AIS_USDT_PAIR, "AIS/USDT pair");
    }

    function _applyPatch() internal {
        vm.etch(PRESALE, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _attack() internal returns (uint256 profit) {
        AISOTHPresaleExploit exploit = new AISOTHPresaleExploit{salt: SALT}(ATTACKER);
        uint256 before = usdt.balanceOf(ATTACKER);
        vm.prank(ATTACKER);
        exploit.attack();
        profit = usdt.balanceOf(ATTACKER) - before;
    }

    /// Control: the unpatched Presale sells its inventory below market and the attacker profits.
    function test_vulnerable_exploitProfits() public {
        uint256 pairUsdtBefore = usdt.balanceOf(AIS_USDT_PAIR);
        uint256 profit = _attack();
        emit log_named_decimal_uint("vulnerable: attacker USDT profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: AIS/USDT pair USDT lost", pairUsdtBefore - usdt.balanceOf(AIS_USDT_PAIR), 18);
        emit log_named_decimal_uint("vulnerable: Presale AIS left", ais.balanceOf(PRESALE), 18);
        assertGt(profit, 30_000 ether, "vulnerable Presale should be exploitable");
    }

    /// The patched Presale: the same attack reverts at buy() and nothing moves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        assertTrue(presale.claimEnabled(), "claims were open at the fork block");
        uint256 presaleAisBefore = ais.balanceOf(PRESALE);
        uint256 presaleUsdtBefore = usdt.balanceOf(PRESALE);
        uint256 pairUsdtBefore = usdt.balanceOf(AIS_USDT_PAIR);
        uint256 attackerBefore = usdt.balanceOf(ATTACKER);

        AISOTHPresaleExploit exploit = new AISOTHPresaleExploit{salt: SALT}(ATTACKER);
        vm.prank(ATTACKER);
        vm.expectRevert(bytes("sale closed"));
        exploit.attack();

        emit log_named_decimal_uint("patched: Presale AIS kept", ais.balanceOf(PRESALE), 18);
        emit log_named_decimal_uint("patched: AIS/USDT pair USDT kept", usdt.balanceOf(AIS_USDT_PAIR), 18);
        assertEq(ais.balanceOf(PRESALE), presaleAisBefore, "Presale inventory intact");
        assertEq(usdt.balanceOf(PRESALE), presaleUsdtBefore, "Presale USDT unchanged");
        assertEq(usdt.balanceOf(AIS_USDT_PAIR), pairUsdtBefore, "AIS/USDT pool not drained");
        assertEq(usdt.balanceOf(ATTACKER), attackerBefore, "attacker gains nothing");
    }

    /// The patched Presale still runs a normal sale: buy while the sale is open, the owner opens
    /// claims, the buyer claims the right amount, and further buys are refused.
    function test_patched_buyThenClaimAfterSaleCloses() public {
        _applyPatch();
        // Rewind to the sale phase: clear claimEnabled (byte 21 of slot 7), keep keeper and paused.
        uint256 flags = uint256(vm.load(PRESALE, FLAGS_SLOT));
        vm.store(PRESALE, FLAGS_SLOT, bytes32(flags & ~(uint256(0xff) << 168)));
        assertFalse(presale.claimEnabled(), "sale phase");
        assertFalse(presale.paused(), "not paused");

        address alice = makeAddr("alice");
        uint256 amount = 1000 ether;
        deal(USDT_TOKEN, alice, amount);
        uint256 expected = amount * 1e18 / presale.price();

        vm.startPrank(alice);
        usdt.approve(PRESALE, amount);
        presale.buy(amount);
        vm.stopPrank();
        assertEq(presale.contributed(alice), amount, "contribution recorded");
        assertEq(presale.expectedTokens(alice), expected, "AIS credited at the presale price");
        assertEq(usdt.balanceOf(alice), 0, "USDT paid");

        vm.prank(presale.owner());
        presale.enableClaim();

        uint256 presaleAisBefore = ais.balanceOf(PRESALE);
        vm.prank(alice);
        presale.claim();
        assertEq(ais.balanceOf(alice), expected, "alice receives her AIS");
        assertEq(presaleAisBefore - ais.balanceOf(PRESALE), expected, "paid from the Presale inventory");
        assertTrue(presale.hasClaimed(alice));
        emit log_named_decimal_uint("patched: alice claimed AIS", expected, 18);

        // With claims open the fixed-price sale is closed.
        deal(USDT_TOKEN, alice, amount);
        vm.startPrank(alice);
        usdt.approve(PRESALE, amount);
        vm.expectRevert(bytes("sale closed"));
        presale.buy(amount);
        vm.stopPrank();
    }
}
