// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CredibleAccountModule only
// accepts an ERC-20 approve whose spender is the module itself, the check Etherspot shipped
// as _validateApproveCall (commit c82e4a1). Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/62847-c-01-sessionkey-owner-can-drain-the-smart-wallet-shieldify-n.sol";

// Patch verification for finding 62847 (session key approves itself and drains the wallet).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62847-c-01-sessionkey-owner-can-drain-the-smart-wallet-shieldify-n_exp.sol.
//
// Run offline: forge test --offline -vv
contract SessionKeyApprovePatchTest is Test {
    /// Same attack, patched module: the session key's approve-to-itself is rejected, so
    /// the wallet's execute reverts with "session" and nothing is transferred.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token usdc = e.usdc();
        Wallet wallet = e.wallet();

        vm.expectRevert(bytes("session"));
        e.run();

        assertEq(usdc.balanceOf(address(this)), 0, "session key got no USDC");
        assertEq(e.profit(), 0, "no profit recorded");
        assertEq(usdc.allowance(address(wallet), address(e)), 0, "no allowance to the session key");

        // The same approve-to-self against a funded wallet: rejected, and the wallet keeps its USDC.
        e.module().addSession(address(this));
        usdc.mint(address(wallet), 1000 ether);
        vm.expectRevert(bytes("session"));
        wallet.execute(address(usdc), abi.encodeWithSelector(usdc.approve.selector, address(this), type(uint256).max));
        vm.expectRevert(bytes("allow"));
        usdc.transferFrom(address(wallet), address(this), 1000 ether);
        assertEq(usdc.balanceOf(address(wallet)), 1000 ether, "wallet keeps its 1000 USDC");
        assertEq(usdc.balanceOf(address(this)), 0, "session key still holds nothing");
    }

    /// The session flow the module is meant for still works: a session key can approve the
    /// module as spender, and calls that target the module itself are still accepted.
    function test_patched_sessionCanStillApproveModule() public {
        Exploit e = new Exploit();
        CredibleAccountModule module = e.module();
        Wallet wallet = e.wallet();
        Token usdt = e.usdt();
        module.addSession(address(this));
        module.setLock(address(usdt), 100 ether);

        bytes memory approveModule = abi.encodeWithSelector(usdt.approve.selector, address(module), 100 ether);
        assertTrue(module.validate(address(this), address(usdt), approveModule), "approve to module allowed");
        wallet.execute(address(usdt), approveModule);
        assertEq(usdt.allowance(address(wallet), address(module)), 100 ether, "module approved for the lock");

        bytes memory approveSelf = abi.encodeWithSelector(usdt.approve.selector, address(this), 100 ether);
        assertFalse(module.validate(address(this), address(usdt), approveSelf), "approve to self rejected");
        assertFalse(module.validate(address(0xBEEF), address(usdt), approveModule), "unknown key rejected");
        // Malformed approve calldata (extra bytes) is rejected, as in Etherspot's length check.
        assertFalse(
            module.validate(address(this), address(usdt), abi.encodePacked(approveModule, uint256(1))),
            "non-68-byte approve rejected"
        );

        // A non-approve call is still accepted only when it targets the module.
        bytes memory moduleCall = abi.encodeWithSelector(module.setLock.selector, address(usdt), 50 ether);
        assertTrue(module.validate(address(this), address(module), moduleCall), "call to module allowed");
        assertFalse(module.validate(address(this), address(usdt), moduleCall), "call to other target rejected");
    }
}
