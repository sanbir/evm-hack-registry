// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.10;

import "forge-std/Test.sol";
import "./LendfMe_clean.sol";

// Patch verification for the Lendf.Me (April 2020) ERC777 re-entrancy.
//
// The fix (patch/fix.diff): MoneyMarket gets a `nonReentrant` modifier (one bool packed
// into the free bytes of `paused`'s slot) on supply, withdraw, borrow, repayBorrow and
// liquidateBorrow. patch/runtime/<address>.hex is the patched source (patch/src/...)
// compiled with the on-chain contract's exact compiler settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode.
//
// The attack is LendfMeExploitV2 from test/LendfMe_clean.sol, the contract the Playground
// replays (same calls as test/LendfMe_exp.sol, without cheatcodes).
//
// Run offline: _shared/run_poc.sh 2020-04-LendfMe_exp --match-path test/LendfMe_patch.sol -vv

interface IMoneyMarketView {
    function supply(address asset, uint256 amount) external returns (uint256);
    function withdraw(address asset, uint256 requestedAmount) external returns (uint256);
    function supplyBalances(address account, address asset) external view returns (uint256 principal, uint256 interestIndex);
    function getSupplyBalance(address account, address asset) external view returns (uint256);
    function paused() external view returns (bool);
}

contract LendfMePatchTest is Test {
    IMoneyMarketView constant MM = IMoneyMarketView(0x0eEe3E3828A45f7601D5F54bF49bB01d1A9dF5ea);
    IERC20 constant IMBTC = IERC20(0x3212b29E33587A00FB1C83346f5dBFA69A458923);
    address constant ATTACKER = 0xA9BF70A420d364e923C74448D9D817d3F2A77822;
    string constant PATCHED_RUNTIME = "patch/runtime/0x0eee3e3828a45f7601d5f54bf49bb01d1a9df5ea.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 9_899_725);
        vm.label(address(MM), "MoneyMarket");
        vm.label(address(IMBTC), "imBTC");
    }

    function _applyPatch() internal {
        vm.etch(address(MM), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Deploy the Playground's exploit and seed it with the attacker's imBTC (the config's
    /// `setup.transferAll`).
    function _deployExploit() internal returns (LendfMeExploitV2 exploit, uint256 seed) {
        exploit = new LendfMeExploitV2(ATTACKER);
        seed = IMBTC.balanceOf(ATTACKER);
        vm.prank(ATTACKER);
        IMBTC.transfer(address(exploit), seed);
    }

    /// Control: on the original MoneyMarket the attacker withdraws its deposit twice.
    function test_vulnerable_doubleWithdraw() public {
        uint256 victimBefore = IMBTC.balanceOf(address(MM));
        (LendfMeExploitV2 exploit, uint256 seed) = _deployExploit();
        exploit.attack();
        uint256 attackerAfter = IMBTC.balanceOf(ATTACKER);
        emit log_named_uint("vulnerable: seed (imBTC units)", seed);
        emit log_named_uint("vulnerable: attacker after", attackerAfter);
        emit log_named_uint("vulnerable: MoneyMarket lost", victimBefore - IMBTC.balanceOf(address(MM)));
        assertEq(seed, 21_595);
        assertEq(attackerAfter, 43_189, "attacker doubles its imBTC");
        assertEq(victimBefore - IMBTC.balanceOf(address(MM)), 21_594, "pool pays the deposit twice");
    }

    /// Patched: the same attack reverts at the nested withdraw() and nothing moves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 victimBefore = IMBTC.balanceOf(address(MM));
        (LendfMeExploitV2 exploit, uint256 seed) = _deployExploit();

        vm.expectRevert(bytes("re-entered"));
        exploit.attack();

        (uint256 principal,) = MM.supplyBalances(address(exploit), address(IMBTC));
        emit log_named_uint("patched: MoneyMarket before", victimBefore);
        emit log_named_uint("patched: MoneyMarket after", IMBTC.balanceOf(address(MM)));
        emit log_named_uint("patched: exploit still holds", IMBTC.balanceOf(address(exploit)));
        assertEq(IMBTC.balanceOf(address(MM)), victimBefore, "pool keeps its imBTC");
        assertEq(IMBTC.balanceOf(address(exploit)), seed, "attacker gains nothing");
        assertEq(IMBTC.balanceOf(ATTACKER), 0, "nothing forwarded to the attacker EOA");
        assertEq(principal, 0, "no phantom supply balance");
    }

    /// The patch keeps the market working: an honest user (no ERC777 hook) supplies and
    /// withdraws imBTC, and the lock is released between calls.
    function test_patched_supplyAndWithdrawStillWork() public {
        _applyPatch();
        address alice = makeAddr("alice");
        vm.prank(ATTACKER);
        IMBTC.transfer(alice, 21_595);
        uint256 victimBefore = IMBTC.balanceOf(address(MM));

        vm.startPrank(alice);
        IMBTC.approve(address(MM), type(uint256).max);
        assertEq(MM.supply(address(IMBTC), 21_594), 0, "supply succeeds");
        assertEq(MM.supply(address(IMBTC), 1), 0, "second supply succeeds (lock released)");
        (uint256 principal,) = MM.supplyBalances(alice, address(IMBTC));
        assertEq(principal, 21_595, "principal records both deposits");
        assertEq(IMBTC.balanceOf(address(MM)), victimBefore + 21_595);

        assertEq(MM.withdraw(address(IMBTC), type(uint256).max), 0, "withdraw succeeds");
        vm.stopPrank();

        (principal,) = MM.supplyBalances(alice, address(IMBTC));
        assertEq(principal, 0, "principal cleared");
        assertEq(IMBTC.balanceOf(alice), 21_595, "alice gets exactly her deposit back");
        assertEq(IMBTC.balanceOf(address(MM)), victimBefore, "pool back where it started");
        assertFalse(MM.paused(), "packed paused flag untouched");
    }
}
