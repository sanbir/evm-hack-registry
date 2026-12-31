// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
import {Exploit} from "./2026-12-SOLAURUM.sol";

// Patch verification for the SOLAURUM (SOU) pair-reserve drain (BNB Chain, 2026-12-15).
//
// The fix (patch/fix.diff): SOU.burnFromPool() only burns out of the SOU/SOL pair for the
// scheduled mining burn, that is when the caller is the mining contract, the admin contract or
// the owner. A burn requested by any other authorized contract returns without burning. The
// public sell helper is such a contract and calls burnFromPool() after every sale, so a sale no
// longer takes SOU out of the pair: it is a plain AMM sale. The drain needs those burns to shrink
// the pair's SOU reserve; without them every sell-and-buy-back round leaves the pair where it was
// and costs the attacker 96% of the SOU sold, so the attack runs out of SOU and reverts.
// One line of code; no storage, interface or constructor change.
//
// patch/runtime/<address>.hex is the patched source compiled with the on-chain contract's
// compiler settings; crypto-training's scripts/build-poc-patch.mjs builds it, and it is the same
// code the EVM Playground runs in "Patched" mode.
//
// Run offline: bash ../_shared/run-poc/run_poc.sh 2026-12-SOLAURUM_exp -vv

interface IERC20 {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

interface ISOU is IERC20 {
    function burnFromPool(uint256 amount) external;
    function miningContract() external view returns (address);
    function adminContract() external view returns (address);
    function owner() external view returns (address);
    function authorized(address) external view returns (bool);
}

interface ISellHelper {
    function sellTIP(uint256 amount) external;
}

interface IRouter {
    function swapExactTokensForTokensSupportingFeeOnTransferTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external;
}

interface IPair {
    function getReserves() external view returns (uint112, uint112, uint32);
}

IERC20 constant SOL = IERC20(0x570A5D26f7765Ecb712C0924E4De545B89fD43dF);
ISOU constant SOU = ISOU(0xFF1abf9B7302E7F5A56C97E94335F544F5200Ae9);
IPair constant PAIR = IPair(0x1f4496498bc9D81740233B1A5D55d5bEe1516B72); // token0 = SOL, token1 = SOU
ISellHelper constant SELL_HELPER = ISellHelper(0xCB3c6c789f905370cc6ee7D6FCa3600239d06FE5);
IRouter constant ROUTER = IRouter(0x10ED43C718714eb63d5aA57B78B54704E256024E);
address constant DEAD = 0x000000000000000000000000000000000000dEaD;

// OpenZeppelin ERC20's error (SOU inherits it): raised when a transfer exceeds the sender's balance.
error ERC20InsufficientBalance(address sender, uint256 balance, uint256 needed);

// An honest holder: buys SOU on the pair and sells it back through the public sell helper.
contract Trader {
    constructor() {
        SOL.approve(address(ROUTER), type(uint256).max);
        SOU.approve(address(SELL_HELPER), type(uint256).max);
    }

    function buy(uint256 solIn) external returns (uint256 got) {
        address[] memory path = new address[](2);
        path[0] = address(SOL);
        path[1] = address(SOU);
        ROUTER.swapExactTokensForTokensSupportingFeeOnTransferTokens(solIn, 0, path, address(this), block.timestamp);
        got = SOU.balanceOf(address(this));
    }

    function sell(uint256 amount) external returns (uint256 solOut) {
        uint256 before = SOL.balanceOf(address(this));
        SELL_HELPER.sellTIP(amount);
        solOut = SOL.balanceOf(address(this)) - before;
    }
}

contract SOLAURUMPatchTest is Test {
    address constant ATTACKER = 0x1111111111111111111111111111111111111111; // Exploit's payee
    string constant PATCHED_RUNTIME = "patch/runtime/0xff1abf9b7302e7f5a56c97e94335f544f5200ae9.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 139_480_298);
        vm.label(address(SOL), "SOL");
        vm.label(address(SOU), "SOU");
        vm.label(address(PAIR), "SOU/SOL pair");
        vm.label(address(SELL_HELPER), "SOU sell helper");
        vm.label(address(ROUTER), "PancakeRouter");
    }

    function _applyPatch() internal {
        vm.etch(address(SOU), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _pairSou() internal view returns (uint256) {
        return SOU.balanceOf(address(PAIR));
    }

    function _pairSol() internal view returns (uint256) {
        return SOL.balanceOf(address(PAIR));
    }

    // ------------------------------------------------------------------
    // The Playground exploit (test/2026-12-SOLAURUM.sol), unchanged
    // ------------------------------------------------------------------

    /// Control: on the original code the Playground exploit takes the pair's SOL.
    function test_vulnerable_exploitDrainsPair() public {
        uint256 pairSolBefore = _pairSol();
        Exploit exploit = new Exploit();
        exploit.run();
        uint256 gain = SOL.balanceOf(ATTACKER);
        emit log_named_decimal_uint("vulnerable: attacker SOL gain", gain, 18);
        emit log_named_decimal_uint("vulnerable: pair SOL before", pairSolBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair SOL after", _pairSol(), 18);
        assertGt(gain, 455 ether, "vulnerable: the attacker should keep about 455.8 SOL");
        assertLt(_pairSol(), 0.1 ether, "vulnerable: the pair's SOL should be drained");
    }

    /// Patched code: the same exploit's sales no longer burn SOU out of the pair. Each
    /// sell-and-buy-back round then leaves the pair's SOU reserve where it was and costs the
    /// exploit 96% of the SOU it sold, so it runs out of SOU and the whole transaction reverts.
    /// The attacker gets nothing and the pair keeps its SOL and its SOU.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 pairSolBefore = _pairSol();
        uint256 pairSouBefore = _pairSou();
        uint256 deadBefore = SOU.balanceOf(DEAD);
        Exploit exploit = new Exploit();

        // Inside the drain loop the exploit tries to sell more SOU than it has left.
        vm.expectPartialRevert(ERC20InsufficientBalance.selector);
        exploit.run();

        emit log_named_decimal_uint("patched: attacker SOL gain", SOL.balanceOf(ATTACKER), 18);
        emit log_named_decimal_uint("patched: pair SOL after", _pairSol(), 18);
        assertEq(SOL.balanceOf(ATTACKER), 0, "patched: attacker gains nothing");
        assertEq(SOL.balanceOf(address(exploit)), 0, "patched: nothing left on the exploit");
        assertEq(_pairSol(), pairSolBefore, "patched: pair SOL untouched");
        assertEq(_pairSou(), pairSouBefore, "patched: pair SOU untouched");
        assertEq(SOU.balanceOf(DEAD), deadBefore, "patched: nothing burned");
    }

    /// The fix does not depend on the attack being one transaction. The same loop run with the
    /// attacker's own 26,000 SOL and one round per block cannot shrink the pair's SOU reserve
    /// either. It stops when it can no longer sell a fifth of the pair's SOU (where the exploit
    /// reverts) and then sells everything it holds, as the exploit's last step does: it ends with a
    /// loss and the pair ends with more SOL than it started with.
    function test_patched_loopWithOwnCapitalLoses() public {
        _applyPatch();
        uint256 pairSolBefore = _pairSol();
        Trader t = new Trader();
        deal(address(SOL), address(t), 26_000 ether);

        t.buy(26_000 ether);
        uint256 pairSouAfterBuy = _pairSou();
        uint256 rounds;
        for (; rounds < 60; rounds++) {
            vm.roll(block.number + 1);
            uint256 amount = _pairSou() / 5;
            if (amount > SOU.balanceOf(address(t))) break;
            t.buy(t.sell(amount));
        }
        uint256 pairSouAfterLoop = _pairSou();
        for (uint256 i = 0; i < 8; i++) {
            vm.roll(block.number + 1);
            uint256 left = SOU.balanceOf(address(t));
            t.sell(i == 7 ? left : left / 2);
        }

        emit log_named_uint("patched: full rounds before the SOU runs short", rounds);
        emit log_named_decimal_uint("patched: pair SOU after the first buy", pairSouAfterBuy, 18);
        emit log_named_decimal_uint("patched: pair SOU after the rounds", pairSouAfterLoop, 18);
        assertGe(pairSouAfterLoop, pairSouAfterBuy, "the rounds did not shrink the pair's SOU reserve");
        uint256 solLeft = SOL.balanceOf(address(t));
        emit log_named_decimal_uint("patched: own-capital loop ends with SOL (of 26000)", solLeft, 18);
        emit log_named_decimal_uint("patched: pair SOL before", pairSolBefore, 18);
        emit log_named_decimal_uint("patched: pair SOL after", _pairSol(), 18);
        assertLt(solLeft, 26_000 ether, "the loop loses money");
        assertGt(_pairSol(), pairSolBefore, "the pair is not drained");
        assertEq(SOU.balanceOf(address(t)), 0, "everything was sold");
    }

    // ------------------------------------------------------------------
    // Functionality on the patched code
    // ------------------------------------------------------------------

    /// Honest sells through the helper on the patched token: two holders sell in the same block,
    /// both are paid SOL, the SOU they sold stays in the pair and nothing is burned out of it.
    function test_patched_sellsStillWorkWithoutPoolBurn() public {
        _applyPatch();
        Trader alice = new Trader();
        Trader bob = new Trader();
        deal(address(SOL), address(alice), 50 ether);
        deal(address(SOL), address(bob), 50 ether);
        uint256 aliceSou = alice.buy(50 ether);
        uint256 bobSou = bob.buy(50 ether);

        uint256 dead0 = SOU.balanceOf(DEAD);
        uint256 pairSou0 = _pairSou();
        uint256 pairSol0 = _pairSol();

        uint256 aliceOut = alice.sell(aliceSou);
        uint256 bobOut = bob.sell(bobSou);

        emit log_named_decimal_uint("patched: sale 1 SOL out", aliceOut, 18);
        emit log_named_decimal_uint("patched: sale 2 SOL out (same block)", bobOut, 18);
        emit log_named_decimal_uint("patched: SOU burned from the pair", SOU.balanceOf(DEAD) - dead0, 18);
        assertGt(aliceOut, 0, "sale 1 pays SOL");
        assertGt(bobOut, 0, "sale 2 pays SOL");
        assertEq(SOU.balanceOf(DEAD), dead0, "no SOU burned out of the pair");
        assertGt(_pairSou(), pairSou0, "the sold SOU stays in the pair");
        assertEq(_pairSol(), pairSol0 - aliceOut - bobOut, "the pair paid exactly the two sellers");
        assertEq(SOU.balanceOf(address(alice)), 0, "alice sold everything");
        assertEq(SOU.balanceOf(address(bob)), 0, "bob sold everything");
        _assertSynced();
    }

    /// The seller is paid the same as before: one honest round trip (buy with 50 SOL, sell it all
    /// back through the helper) returns exactly the same SOL on the patched token as on the
    /// original. The only difference is that the original then burns SOU out of the pair and the
    /// patched token leaves it there.
    function test_patched_sellerProceedsMatchOriginal() public {
        uint256 snap = vm.snapshotState();
        (uint256 solOutV, uint256 burnV, uint256 pairSolV, uint256 pairSouV) = _roundTrip();
        vm.revertToState(snap);

        _applyPatch();
        (uint256 solOutP, uint256 burnP, uint256 pairSolP, uint256 pairSouP) = _roundTrip();

        emit log_named_decimal_uint("original: SOL back from 50 SOL round trip", solOutV, 18);
        emit log_named_decimal_uint("patched:  SOL back from 50 SOL round trip", solOutP, 18);
        emit log_named_decimal_uint("original: pool burn (SOU)", burnV, 18);
        emit log_named_decimal_uint("patched:  pool burn (SOU)", burnP, 18);
        assertEq(solOutP, solOutV, "same SOL out");
        assertEq(pairSolP, pairSolV, "same pair SOL");
        assertGt(burnV, 0, "the original burns from the pair after the sale");
        assertEq(burnP, 0, "the patched token does not");
        assertEq(pairSouP, pairSouV + burnV, "the SOU the original burned is still in the pair");
        assertLt(solOutP, 50 ether, "an honest round trip only pays fees");
    }

    /// The scheduled burn still works for the three callers that keep it (TIPMine.mine() calls
    /// burnFromPool as the mining contract), the sell helper's own call returns without burning,
    /// and callers outside the mining roles are still rejected.
    function test_patched_miningBurnStillWorks() public {
        _applyPatch();
        address[3] memory burners = [SOU.miningContract(), SOU.adminContract(), SOU.owner()];
        for (uint256 i = 0; i < burners.length; i++) {
            uint256 amount = _pairSou() / 100;
            uint256 pairBefore = _pairSou();
            uint256 deadBefore = SOU.balanceOf(DEAD);
            vm.prank(burners[i]);
            SOU.burnFromPool(amount);
            assertEq(_pairSou(), pairBefore - amount, "pair SOU reduced by the burn");
            assertEq(SOU.balanceOf(DEAD), deadBefore + amount, "burned SOU is at 0xdead");
            _assertSynced();
        }

        // The sell helper is only `authorized`: its request is accepted and burns nothing.
        assertTrue(SOU.authorized(address(SELL_HELPER)), "the helper is an authorized caller");
        uint256 pairSou = _pairSou();
        uint256 dead = SOU.balanceOf(DEAD);
        vm.prank(address(SELL_HELPER));
        SOU.burnFromPool(pairSou / 100);
        assertEq(_pairSou(), pairSou, "helper request: pair SOU unchanged");
        assertEq(SOU.balanceOf(DEAD), dead, "helper request: nothing burned");

        // Callers outside the mining roles are still rejected.
        vm.expectRevert(bytes("!mining"));
        SOU.burnFromPool(1);
    }

    /// Why the fix skips the helper's burn instead of reverting it. The sell helper is unverified,
    /// so this checks its behaviour on the fork (original code): when burnFromPool() reverts,
    /// sellTIP() reverts with the same data. Rejecting the helper's call would therefore block
    /// every sale through the helper.
    function test_helperRevertsWhenPoolBurnReverts() public {
        Trader t = new Trader();
        deal(address(SOL), address(t), 50 ether);
        uint256 got = t.buy(50 ether);

        vm.mockCallRevert(address(SOU), abi.encodeWithSelector(ISOU.burnFromPool.selector), "burn reverted");
        vm.expectRevert(bytes("burn reverted"));
        t.sell(got);
    }

    function _roundTrip() internal returns (uint256 solOut, uint256 burned, uint256 pairSol, uint256 pairSou) {
        Trader t = new Trader();
        deal(address(SOL), address(t), 50 ether);
        uint256 dead0 = SOU.balanceOf(DEAD);
        uint256 got = t.buy(50 ether);
        solOut = t.sell(got);
        burned = SOU.balanceOf(DEAD) - dead0;
        pairSol = _pairSol();
        pairSou = _pairSou();
    }

    function _assertSynced() internal view {
        (uint112 r0, uint112 r1,) = PAIR.getReserves();
        assertEq(uint256(r0), _pairSol(), "pair SOL reserve in sync");
        assertEq(uint256(r1), _pairSou(), "pair SOU reserve in sync");
    }
}
