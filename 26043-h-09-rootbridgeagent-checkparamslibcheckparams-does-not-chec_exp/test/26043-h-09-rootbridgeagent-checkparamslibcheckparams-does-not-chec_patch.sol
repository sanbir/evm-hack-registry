// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched copy: checkParams and the inlined check in RootBridgeAgent.bridgeIn reject a
// deposit unless getLocalTokenFromUnder(token) == hToken, as Maia commit 275496d does.
// The Exploit and its run() are otherwise the original file.
import "../patch/src/test/26043-h-09-rootbridgeagent-checkparamslibcheckparams-does-not-chec.sol";

// Patch verification for finding 26043 (checkParams does not bind token to hToken).
// The control (10 USDC mints 10 global hEther on the original code) is the PoC's own
// test, test/26043-h-09-rootbridgeagent-checkparamslibcheckparams-does-not-chec_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract MaiaCheckParamsMismatchPatchTest is Test {
    /// Same run, patched root: bridgeIn refuses the USDC/hEther pair, so the exploit's
    /// require that it received 10 global hEther reverts and the USDC pull rolls back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.usdc().balanceOf(address(e)), 10 ether, "seeded 10 USDC");
        assertEq(e.globalHEther().balanceOf(address(e)), 0, "no ghETH yet");

        vm.expectRevert(bytes("minted 10 hEther for 10 USDC"));
        e.run();

        assertEq(e.globalHEther().balanceOf(address(e)), 0, "no ghETH minted");
        assertEq(e.globalHUSDC().balanceOf(address(e)), 0, "no ghUSDC minted");
        assertEq(e.attackerHEther(), 0, "recorded hEther balance stays 0");
        assertEq(e.usdc().balanceOf(address(e)), 10 ether, "10 USDC restored");
        assertEq(e.usdc().balanceOf(address(e.branchPort())), 0, "branch port kept nothing");
        emit log_named_uint("ghETH after blocked run", e.globalHEther().balanceOf(address(e)));
        emit log_named_uint("USDC still held", e.usdc().balanceOf(address(e)));
    }

    /// An honest deposit of USDC names hUSDC and receives global hUSDC; WETH names
    /// hEther and receives global hEther. A mismatched bridgeIn returns false and
    /// mints nothing. A deposit larger than amount is still rejected.
    function test_patched_matchedDepositMintsPairedGlobalToken() public {
        Exploit e = new Exploit();
        address user = address(0xBEEF);
        e.usdc().mint(user, 10 ether);
        e.weth().mint(user, 4 ether);

        vm.startPrank(user);
        e.usdc().approve(address(e.branchPort()), 10 ether);
        e.branch().callOutAndBridge(
            CheckParamsLib.DepositParams({
                hToken: address(e.hUSDC()),
                token: address(e.usdc()),
                amount: 10 ether,
                deposit: 10 ether
            }),
            user
        );
        vm.stopPrank();

        assertEq(e.globalHUSDC().balanceOf(user), 10 ether, "10 USDC mints 10 ghUSDC");
        assertEq(e.globalHEther().balanceOf(user), 0, "USDC does not mint ghETH");
        assertEq(e.usdc().balanceOf(address(e.branchPort())), 10 ether, "port holds the USDC");
        assertEq(e.usdc().balanceOf(user), 0, "user spent the USDC");

        vm.startPrank(user);
        e.weth().approve(address(e.branchPort()), 4 ether);
        e.branch().callOutAndBridge(
            CheckParamsLib.DepositParams({
                hToken: address(e.hEther()),
                token: address(e.weth()),
                amount: 4 ether,
                deposit: 4 ether
            }),
            user
        );
        vm.stopPrank();

        assertEq(e.globalHEther().balanceOf(user), 4 ether, "4 WETH mints 4 ghETH");
        assertEq(e.weth().balanceOf(address(e.branchPort())), 4 ether, "port holds the WETH");
        assertEq(e.globalHUSDC().balanceOf(user), 10 ether, "ghUSDC unchanged");

        uint256 ghEth = e.globalHEther().balanceOf(user);
        uint256 ghUsdc = e.globalHUSDC().balanceOf(user);
        bool accepted = e.root().bridgeIn(
            user,
            CheckParamsLib.DepositParams({
                hToken: address(e.hEther()),
                token: address(e.usdc()),
                amount: 10 ether,
                deposit: 10 ether
            })
        );
        assertFalse(accepted, "USDC/hEther rejected");
        assertEq(e.globalHEther().balanceOf(user), ghEth, "mismatch mints no ghETH");
        assertEq(e.globalHUSDC().balanceOf(user), ghUsdc, "mismatch mints no ghUSDC");

        accepted = e.root().bridgeIn(
            user,
            CheckParamsLib.DepositParams({
                hToken: address(e.hUSDC()),
                token: address(0x1234),
                amount: 1 ether,
                deposit: 1 ether
            })
        );
        assertFalse(accepted, "unregistered underlying rejected");
        assertEq(e.globalHUSDC().balanceOf(user), ghUsdc, "unknown token mints nothing");

        accepted = e.root().bridgeIn(
            user,
            CheckParamsLib.DepositParams({
                hToken: address(e.hUSDC()),
                token: address(e.usdc()),
                amount: 1 ether,
                deposit: 2 ether
            })
        );
        assertFalse(accepted, "deposit greater than amount");
        assertEq(e.globalHUSDC().balanceOf(user), ghUsdc, "oversized deposit mints nothing");

        accepted = e.root().bridgeIn(
            user,
            CheckParamsLib.DepositParams({
                hToken: address(e.hUSDC()),
                token: address(e.usdc()),
                amount: 1 ether,
                deposit: 1 ether
            })
        );
        assertTrue(accepted, "matched USDC/hUSDC accepted");
        assertEq(e.globalHUSDC().balanceOf(user), ghUsdc + 1 ether, "another 1 ghUSDC");

        // No new underlying (deposit == 0): only the local-hToken check applies, and nothing is minted.
        accepted = e.root().bridgeIn(
            user,
            CheckParamsLib.DepositParams({
                hToken: address(e.hEther()),
                token: address(e.usdc()),
                amount: 5 ether,
                deposit: 0
            })
        );
        assertTrue(accepted, "zero deposit still accepted for a local hToken");
        assertEq(e.globalHEther().balanceOf(user), ghEth, "zero deposit mints nothing");

        emit log_named_uint("honest ghUSDC", e.globalHUSDC().balanceOf(user));
        emit log_named_uint("honest ghETH", e.globalHEther().balanceOf(user));
    }
}
