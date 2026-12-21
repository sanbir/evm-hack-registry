// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Module.update()
// reverts while pool.inSwap() is true, the same pool-lock check Valantis shipped
// as whenPoolNotLocked on stHYPEWithdrawalModule.update. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/56683-vlts3-13-direct-theft-of-surplus-balance-when-unstaking-sthy.sol";

contract PatchPayer {
    function pay(Pool pool, uint256 amount) external {
        pool.swap(amount, false);
    }
}

contract PatchCallbackAttacker {
    Module internal module;

    constructor(Module _module) {
        module = _module;
    }

    function onSwap(uint256) external {
        module.update();
    }

    function go(Pool pool) external {
        pool.swap(100 ether, true);
    }
}

// Patch verification for finding 56683 (surplus token1 donated during a swap callback
// is counted as the caller's payment). The control (the attack succeeds on the
// original code) is the PoC's own test,
// test/56683-vlts3-13-direct-theft-of-surplus-balance-when-unstaking-sthy_exp.sol.
//
// Run offline: cd 56683-vlts3-13-direct-theft-of-surplus-balance-when-unstaking-sthy_exp && forge test --offline -vv
contract Finding56683PatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;

    /// Same Exploit, patched Module: the callback's update() reverts, so the surplus
    /// cannot pay for the swap. run() deploys the victim inside the reverting call,
    /// so a second copy of the same swap+callback path asserts the module still holds 100.
    function test_patched_exploitBlocked() public {
        vm.deal(address(this), 200 ether);
        Exploit e = new Exploit();
        vm.expectRevert(bytes("in swap"));
        e.run{value: 100 ether}();
        assertEq(address(e.token0()), address(0), "run rolled back");

        Token0 token0 = new Token0();
        Token1 token1 = new Token1();
        Pool pool = new Pool(token0, token1);
        token0.mint(address(pool), 100 ether);
        Module module = new Module(pool, token1);
        (bool ok,) = address(module).call{value: 100 ether}("");
        assertTrue(ok, "funded");
        PatchCallbackAttacker attacker = new PatchCallbackAttacker(module);
        vm.expectRevert(bytes("in swap"));
        attacker.go(pool);

        assertEq(address(module).balance, 100 ether, "surplus stays");
        assertEq(token0.balanceOf(address(pool)), 100 ether, "pool keeps 100 token0");
        assertEq(token0.balanceOf(address(attacker)), 0, "caller got no token0");
        assertEq(token1.balanceOf(address(pool)), 0, "pool got no donated token1");
        assertEq(token1.balanceOf(ATTACKER), 0, "attacker paid nothing and received nothing");
    }

    /// update() still wraps surplus and sends it to the pool when no swap is running.
    function test_patched_updateDonatesSurplusOutsideSwap() public {
        vm.deal(address(this), 100 ether);
        Token0 token0 = new Token0();
        Token1 token1 = new Token1();
        Pool pool = new Pool(token0, token1);
        Module module = new Module(pool, token1);
        (bool ok,) = address(module).call{value: 100 ether}("");
        assertTrue(ok, "funded");

        module.update();

        assertEq(address(module).balance, 0, "native surplus wrapped");
        assertEq(token1.balanceOf(address(pool)), 100 ether, "pool received 100 token1");
        assertEq(token1.balanceOf(address(module)), 0, "module holds no leftover token1");
        assertTrue(module.donated(), "donation recorded");
        assertEq(module.surplusLeft(), 100 ether, "surplus recorded");
    }

    /// A swap with the callback flag off still pulls the caller's own token1.
    function test_patched_paidSwapStillWorks() public {
        vm.deal(address(this), 200 ether);
        Token0 token0 = new Token0();
        Token1 token1 = new Token1();
        Pool pool = new Pool(token0, token1);
        token0.mint(address(pool), 100 ether);
        Module module = new Module(pool, token1);
        (bool ok,) = address(module).call{value: 100 ether}("");
        assertTrue(ok, "funded");

        token1.deposit{value: 100 ether}();
        PatchPayer payer = new PatchPayer();
        token1.transfer(address(payer), 100 ether);
        payer.pay(pool, 100 ether);

        assertEq(token0.balanceOf(address(payer)), 100 ether, "paid 100 token1 for 100 token0");
        assertEq(address(module).balance, 100 ether, "surplus still in the module");
        assertEq(token1.balanceOf(address(pool)), 100 ether, "pool holds the caller's payment");
    }
}
