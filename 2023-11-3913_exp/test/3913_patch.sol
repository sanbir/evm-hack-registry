// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The cheatcode-free copy of the attack the EVM Playground runs (Exploit + NewContract).
import {Exploit} from "./2023-11-3913.sol";

// Patch verification for the 3913 token (Nov 2023) skim / invite-bonus drain.
//
// The fix (patch/fix.diff): _transfer() pays the 6% invite bonus on a transfer out of a
// pair only when _isPaidBuy() sees that the pair already received at least the spot
// value of the tokens in its other token. pair.skim() of donated tokens pays nothing,
// so it earns no bonus. The patched runtime in patch/runtime/<address>.hex is the
// patched source (patch/src/T3913.sol) compiled with the on-chain contract's exact
// compiler settings; it is built by crypto-training's scripts/build-poc-patch.mjs and
// is the same code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2023-11-3913_exp --match-path test/3913_patch.sol -vv

interface IToken {
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function approve(address, uint256) external returns (bool);
}

interface IRouter {
    function swapExactTokensForTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external returns (uint256[] memory amounts);
}

contract T3913PatchTest is Test {
    address constant T3913 = 0xd74F28c6E0E2c09881Ef2d9445F158833c174775;
    address constant PAIR = 0x715762906489D5D671eA3eC285731975DA617583; // BUSD/3913
    address constant INVITE_VAULT = 0x570C19331c1B155C21ccD6C2D8e264785cc6F015; // _smartVault_invite
    address constant BUSD = 0x55d398326f99059fF775485246999027B3197955;
    IRouter constant ROUTER = IRouter(0x10ED43C718714eb63d5aA57B78B54704E256024E);
    string constant PATCHED_RUNTIME = "patch/runtime/0xd74f28c6e0e2c09881ef2d9445f158833c174775.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 33_132_467);
        vm.label(T3913, "3913");
        vm.label(PAIR, "pair");
        vm.label(INVITE_VAULT, "_smartVault_invite");
    }

    function _applyPatch() internal {
        vm.etch(T3913, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: on the original code the attack nets ~31,354.82 BUSD out of the pools.
    function test_vulnerable_skimLoopDrainsPools() public {
        uint256 pairBusdBefore = IToken(BUSD).balanceOf(PAIR);
        uint256 vaultBefore = IToken(T3913).balanceOf(INVITE_VAULT);
        Exploit exploit = _deployExploit();
        exploit.run();
        uint256 profit = IToken(BUSD).balanceOf(address(exploit));
        emit log_named_decimal_uint("vulnerable: attacker BUSD profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: BUSD/3913 pair BUSD lost", pairBusdBefore - IToken(BUSD).balanceOf(PAIR), 18);
        emit log_named_decimal_uint("vulnerable: invite vault 3913 paid out", vaultBefore - IToken(T3913).balanceOf(INVITE_VAULT), 18);
        assertEq(profit, 31_354_821_282_527_587_092_356, "the original token is drained");
    }

    /// The same attack against the patched token: skim() earns no bonus, so every donate -> skim
    /// cycle loses the 3% buy fee (650.5e27 -> 465.3e27 3913 over ten cycles) and the invite vault
    /// is never emptied. The loop then leaves the tokens in the helper and the sell step underflows
    /// in 3913's own `amount.sub(0.001e18)`; the whole transaction, flash loans included, reverts.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 pairBusdBefore = IToken(BUSD).balanceOf(PAIR);
        uint256 vaultBefore = IToken(T3913).balanceOf(INVITE_VAULT);
        Exploit exploit = _deployExploit();
        vm.expectRevert(bytes("SafeMath: subtraction overflow"));
        exploit.run();
        emit log_named_decimal_uint("patched: attacker BUSD", IToken(BUSD).balanceOf(address(exploit)), 18);
        assertEq(IToken(BUSD).balanceOf(address(exploit)), 0, "attacker gains nothing");
        assertEq(IToken(BUSD).balanceOf(PAIR), pairBusdBefore, "pair keeps its BUSD");
        assertEq(IToken(T3913).balanceOf(INVITE_VAULT), vaultBefore, "invite vault keeps its 3913");
    }

    /// The patched token still pays the 6% invite bonus on a genuine router buy.
    function test_patched_inviteBonusOnRealBuy() public {
        _applyPatch();
        address alice = makeAddr("alice"); // inviter
        address bob = makeAddr("bob"); // invitee
        deal(BUSD, alice, 100 ether);
        deal(BUSD, bob, 1_000 ether);

        _buy(alice, 100 ether);
        // bind the invite: alice -> bob, then bob -> alice makes alice bob's inviter
        vm.prank(alice);
        IToken(T3913).transfer(bob, 1 ether);
        vm.prank(bob);
        IToken(T3913).transfer(alice, 0.5 ether);

        uint256 aliceBefore = IToken(T3913).balanceOf(alice);
        uint256 vaultBefore = IToken(T3913).balanceOf(INVITE_VAULT);
        uint256 bobBefore = IToken(T3913).balanceOf(bob);
        uint256 out = _buy(bob, 1_000 ether);
        uint256 bonus = out * 600 / 10_000;
        emit log_named_decimal_uint("bob bought (pair out)", out, 18);
        emit log_named_decimal_uint("alice invite bonus", IToken(T3913).balanceOf(alice) - aliceBefore, 18);
        assertGt(out, 0);
        assertEq(IToken(T3913).balanceOf(alice) - aliceBefore, bonus, "inviter gets 6% of the buy");
        assertEq(vaultBefore - IToken(T3913).balanceOf(INVITE_VAULT), bonus, "paid from the invite vault");
        assertEq(IToken(T3913).balanceOf(bob) - bobBefore, out - (out * 100 / 10_000 + out * 200 / 10_000), "buyer gets the buy minus the 3% fee");
    }

    /// A skim of donated tokens to an invitee pays no bonus on the patched token.
    function test_patched_skimPaysNoBonus() public {
        _applyPatch();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        deal(BUSD, alice, 100 ether);
        _buy(alice, 100 ether);
        vm.prank(alice);
        IToken(T3913).transfer(bob, 1 ether);
        vm.prank(bob);
        IToken(T3913).transfer(alice, 0.5 ether);

        uint256 donation = IToken(T3913).balanceOf(alice) / 2;
        deal(BUSD, alice, 1);
        vm.startPrank(alice);
        IToken(BUSD).transfer(PAIR, 1);
        IToken(T3913).transfer(PAIR, donation);
        vm.stopPrank();
        uint256 aliceBefore = IToken(T3913).balanceOf(alice);
        uint256 vaultBefore = IToken(T3913).balanceOf(INVITE_VAULT);
        IPancakeSkim(PAIR).skim(bob);
        assertEq(IToken(T3913).balanceOf(alice), aliceBefore, "no bonus for the inviter");
        assertEq(IToken(T3913).balanceOf(INVITE_VAULT), vaultBefore, "invite vault untouched");
    }

    /// CREATE2: the fork state already has code at this test contract's first CREATE address
    /// (the original PoC's helper), so a plain `new` collides.
    function _deployExploit() internal returns (Exploit) {
        return new Exploit{salt: bytes32(uint256(3913))}();
    }

    function _buy(address who, uint256 busdIn) internal returns (uint256 out) {
        address[] memory path = new address[](2);
        path[0] = BUSD;
        path[1] = T3913;
        vm.startPrank(who);
        IToken(BUSD).approve(address(ROUTER), busdIn);
        out = ROUTER.swapExactTokensForTokens(busdIn, 0, path, who, block.timestamp)[1];
        vm.stopPrank();
    }
}

interface IPancakeSkim {
    function skim(address to) external;
}
