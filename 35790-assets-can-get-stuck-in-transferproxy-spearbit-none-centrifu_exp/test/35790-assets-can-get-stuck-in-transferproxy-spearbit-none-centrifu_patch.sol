// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): before the pull,
// PoolManager.transferAssets has the TransferProxy approve the manager for
// type(uint256).max when it has no allowance yet, the approve-if-zero step Centrifuge
// shipped in TransferProxy.transfer (liquidity-pools commit 7b367a6). Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/35790-assets-can-get-stuck-in-transferproxy-spearbit-none-centrifu.sol";

// Patch verification for finding 35790 (assets stuck in TransferProxy).
// The control (the assets stay in the proxy on the original code) is the PoC's own test,
// test/35790-assets-can-get-stuck-in-transferproxy-spearbit-none-centrifu_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding35790PatchTest is Test {
    /// Same run, patched manager: the pull now moves the 1,000,000 RWA to the escrow, so
    /// the run's check that the pull failed (`require(pulled == false)`) reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset asset = e.asset();
        TransferProxy proxy = e.proxy();
        Escrow escrow = e.escrow();
        PoolManager manager = e.manager();
        uint256 amount = e.AMOUNT();

        vm.expectRevert(bytes("pulled"));
        e.run();

        // The run was rolled back: nothing is left stranded in the proxy.
        assertEq(asset.balanceOf(address(proxy)), 0, "nothing stuck in the proxy");
        assertEq(e.stuck(), 0, "no stuck amount recorded");

        // The same state the run builds (1,000,000 RWA sent into the proxy) is now forwarded.
        vm.prank(address(e)); // the Exploit deployed the token and is its minter
        asset.mint(address(proxy), amount);
        assertEq(asset.allowance(address(proxy), address(manager)), 0, "no allowance before the pull");

        assertTrue(manager.transferAssets(address(asset), amount), "pull succeeds");
        assertEq(asset.balanceOf(address(proxy)), 0, "proxy emptied");
        assertEq(escrow.balance(address(asset)), amount, "escrow received 1,000,000 RWA");
        assertEq(asset.allowance(address(proxy), address(manager)), type(uint256).max, "manager approved");
        emit log_named_decimal_uint("patched: escrow balance", escrow.balance(address(asset)), 18);
        emit log_named_decimal_uint("patched: proxy balance", asset.balanceOf(address(proxy)), 18);
    }

    /// The patched manager keeps working across deposits: the approval is granted once and
    /// reused, partial pulls move exactly the requested amount, and a pull larger than
    /// the proxy's balance still reverts instead of creating tokens.
    function test_patched_repeatedDepositsAreForwarded() public {
        Asset asset = new Asset();
        TransferProxy proxy = new TransferProxy();
        Escrow escrow = new Escrow();
        PoolManager manager = new PoolManager(proxy, escrow);

        asset.mint(address(proxy), 100 ether);
        assertTrue(manager.transferAssets(address(asset), 40 ether), "first pull");
        assertEq(asset.balanceOf(address(proxy)), 60 ether, "proxy keeps the rest");
        assertEq(escrow.balance(address(asset)), 40 ether, "escrow got 40");
        assertEq(asset.allowance(address(proxy), address(manager)), type(uint256).max, "approved once, max");

        asset.mint(address(proxy), 50 ether);
        assertTrue(manager.transferAssets(address(asset), 110 ether), "second pull reuses the approval");
        assertEq(asset.balanceOf(address(proxy)), 0, "proxy emptied");
        assertEq(escrow.balance(address(asset)), 150 ether, "escrow got all 150");
        assertEq(asset.allowance(address(proxy), address(manager)), type(uint256).max, "allowance unchanged");

        vm.expectRevert(); // arithmetic underflow: cannot pull more than the proxy holds
        manager.transferAssets(address(asset), 1);
    }
}
