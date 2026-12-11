// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SwapImpl.initialize()
// can run only once; any later call reverts with AlreadyInitialized(), the guard the
// Pashov Audit Group recommended for C-01. Everything else, including the Exploit and
// the attack it runs, is byte-for-byte the vulnerable file.
import "../patch/src/test/63937-c-01-anyone-can-re-initialize-the-swapproxy-pashov-audit-gro.sol";

// Patch verification for finding 63937 (anyone can re-initialize the swapProxy).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/63937-c-01-anyone-can-re-initialize-the-swapproxy-pashov-audit-gro_exp.sol.
//
// Run offline: forge test --offline -vv
contract SwapProxyReinitPatchTest is Test {
    uint256 constant ROYALTIES = 100e18;

    /// Same attack, patched SwapImpl: the attacker's second initialize() reverts, so the
    /// malicious permit2 never gets an allowance and run() reverts as a whole.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        WETH9 weth = exploit.weth();
        SwapImpl vuln = exploit.vuln();

        vm.expectRevert(SwapImpl.AlreadyInitialized.selector);
        exploit.run();

        assertEq(exploit.drained(), 0, "nothing drained");
        assertEq(weth.balanceOf(address(exploit)), 0, "attacker got no WETH");
        assertEq(weth.allowance(address(vuln), address(exploit.evil())), 0, "no allowance for the malicious permit2");
    }

    /// The same steps with the royalties actually sitting in the initialized proxy:
    /// re-initialization reverts, the malicious permit2 has no allowance to spend, and
    /// the proxy keeps its 100 WETH and its honest router/permit2.
    function test_patched_reinitRevertsAndRoyaltiesStay() public {
        WETH9 weth = new WETH9();
        SwapImpl proxy = new SwapImpl();
        MaliciousPermit2 honestPermit2 = new MaliciousPermit2();
        address router = address(0xA11CE);
        proxy.initialize(router, address(honestPermit2), address(weth), 3000, 50);
        weth.mint(address(proxy), ROYALTIES);

        address attacker = address(0xBAD);
        MaliciousPermit2 evil = new MaliciousPermit2();
        vm.prank(attacker);
        vm.expectRevert(SwapImpl.AlreadyInitialized.selector);
        proxy.initialize(attacker, address(evil), address(weth), 3000, 50);

        vm.prank(attacker);
        vm.expectRevert(bytes("insufficient allowance"));
        evil.drain(IERC20(address(weth)), address(proxy), attacker);

        assertEq(weth.balanceOf(address(proxy)), ROYALTIES, "proxy keeps its royalties");
        assertEq(weth.balanceOf(attacker), 0, "attacker got nothing");
        assertEq(proxy.router(), router, "router unchanged");
        assertEq(proxy.permit2(), address(honestPermit2), "permit2 unchanged");
    }

    /// The deployment-time initialize() still works: it stores the router and permit2
    /// and gives the honest permit2 its WETH allowance.
    function test_patched_firstInitializeStillWorks() public {
        WETH9 weth = new WETH9();
        SwapImpl proxy = new SwapImpl();
        MaliciousPermit2 honestPermit2 = new MaliciousPermit2();
        address router = address(0xA11CE);

        proxy.initialize(router, address(honestPermit2), address(weth), 3000, 50);

        assertEq(proxy.router(), router, "router set");
        assertEq(proxy.permit2(), address(honestPermit2), "permit2 set");
        assertEq(weth.allowance(address(proxy), address(honestPermit2)), type(uint256).max, "permit2 approved");

        // The configured permit2 can move the proxy's WETH, as the swap path needs.
        weth.mint(address(proxy), 1e18);
        honestPermit2.drain(IERC20(address(weth)), address(proxy), router);
        assertEq(weth.balanceOf(router), 1e18, "configured permit2 can pull WETH");
    }
}
