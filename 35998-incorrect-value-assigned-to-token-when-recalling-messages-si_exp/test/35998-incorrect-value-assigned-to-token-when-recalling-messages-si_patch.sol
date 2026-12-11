// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vault.onMessageRecalled
// decodes the CanonicalERC20 struct and refunds ctoken.addr, the fix Taiko shipped in
// taiko-mono PR 15582. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the run it performs.
import "../patch/src/test/35998-incorrect-value-assigned-to-token-when-recalling-messages-si.sol";

// Patch verification for finding 35998 (ERC20Vault.onMessageRecalled decodes the user as the token).
// The control (the refund is lost on the original code) is the PoC's own test,
// test/35998-incorrect-value-assigned-to-token-when-recalling-messages-si_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding35998PatchTest is Test {
    uint256 internal constant N = 1_000 ether;

    /// Same run, patched vault: the recall reads the real token and refunds the 1000, so the
    /// exploit's check that the decoded token is the user fails and nothing is left stuck.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset token = e.token();
        Vault vault = e.vault();

        vm.expectRevert(bytes("user"));
        e.run();

        // The run was rolled back: no stuck refund was recorded.
        assertEq(vault.lost(), 0, "nothing lost");
        assertEq(vault.refunded(), 0, "nothing recorded");
        assertEq(e.stuck(), 0, "no stuck amount");

        // The same recall the exploit makes, with the same 1000 in the vault, now pays the user.
        token.mint(address(vault), N);
        vault.onMessageRecalled(e.payload());
        assertEq(vault.decoded(), address(token), "decoded is the real token");
        assertEq(vault.refunded(), N, "refunded 1000");
        assertEq(vault.lost(), 0, "lost 0");
        assertEq(token.balanceOf(address(e)), N, "user paid 1000");
        assertEq(token.balanceOf(address(vault)), 0, "vault empty");
        console2.log("patched refund to user", token.balanceOf(address(e)));
        console2.log("patched vault balance", token.balanceOf(address(vault)));
    }

    /// The patched recall refunds the message owner whatever the user/to words hold, matches the
    /// fixed control path, and still refunds nothing for a token the vault does not hold.
    function test_patched_recallRefundsCanonicalToken() public {
        Asset real = new Asset();
        address owner = makeAddr("owner");
        Vault vault = new Vault(real, owner);
        real.mint(address(vault), 750 ether);

        // user and to are unrelated addresses: only ctoken.addr decides which token is refunded.
        bytes memory data = abi.encodeWithSelector(
            vault.receiveToken.selector,
            Vault.CanonicalERC20({addr: address(real), chainId: 167}),
            makeAddr("someUser"),
            makeAddr("someRecipient"),
            uint256(300 ether)
        );
        vault.onMessageRecalled(data);
        assertEq(vault.decoded(), address(real), "token from CanonicalERC20.addr");
        assertEq(real.balanceOf(owner), 300 ether, "owner refunded 300");
        assertEq(real.balanceOf(address(vault)), 450 ether, "vault keeps the rest");
        assertEq(vault.lost(), 0, "nothing lost");

        // Same payload through the already-correct path gives the same result.
        vault.onMessageRecalledFixed(data);
        assertEq(real.balanceOf(owner), 600 ether, "fixed path refunds the same 300");

        // A recall naming a token this vault does not handle refunds none of the real token,
        // even when the user word happens to be the real token's address.
        Vault fresh = new Vault(real, owner);
        real.mint(address(fresh), 100 ether);
        Asset other = new Asset();
        bytes memory otherData = abi.encodeWithSelector(
            fresh.receiveToken.selector,
            Vault.CanonicalERC20({addr: address(other), chainId: 167}),
            address(real),
            owner,
            uint256(100 ether)
        );
        fresh.onMessageRecalled(otherData);
        assertEq(fresh.decoded(), address(other), "decoded the other token, not the user word");
        assertEq(fresh.refunded(), 0, "no refund");
        assertEq(real.balanceOf(address(fresh)), 100 ether, "real token untouched");
    }
}
