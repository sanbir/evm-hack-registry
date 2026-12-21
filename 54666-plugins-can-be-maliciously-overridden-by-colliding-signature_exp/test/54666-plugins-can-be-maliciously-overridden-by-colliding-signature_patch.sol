// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched copy: installPlugin reverts with PRBProxyRegistry_PluginMethodCollision
// when the selector is already bound (PaulRBerg/prb-proxy#121).
import "../patch/src/test/54666-plugins-can-be-maliciously-overridden-by-colliding-signature.sol";

// The control (the attack succeeds on the original code) is
// test/54666-plugins-can-be-maliciously-overridden-by-colliding-signature_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract PluginOverridePatchTest is Test {
    uint128 internal constant REFUND = 1000e18;

    /// Same attack, patched proxy: the second install reverts, so the cancel never runs.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();

        vm.expectRevert(
            abi.encodeWithSelector(
                PRBProxyLike.PRBProxyRegistry_PluginMethodCollision.selector,
                address(e.goodPlugin()),
                address(e.badPlugin()),
                SablierPlugin.onStreamCanceled.selector
            )
        );
        e.run();

        assertEq(token.balanceOf(address(e.treasury())), 0, "treasury received nothing");
        assertEq(token.balanceOf(address(e.alice())), 0, "alice untouched");
        assertEq(token.balanceOf(address(e.proxy())), 0, "proxy empty");
        assertEq(token.balanceOf(address(e)), REFUND, "deposit stayed with the exploit");
        assertEq(e.proxy().plugins(SablierPlugin.onStreamCanceled.selector), address(0), "no plugin bound");

        console2.log("treasury STREAM", token.balanceOf(address(e.treasury())));
        console2.log("exploit STREAM", token.balanceOf(address(e)));
    }

    /// An honest install still binds a free selector, a second plugin with a different
    /// selector still installs, and a cancel refunds the proxy owner.
    function test_patched_cancelRefundsOwner() public {
        MockToken token = new MockToken();
        Alice alice = new Alice();
        PRBProxyLike proxy = new PRBProxyLike(address(alice));
        SablierPlugin good = new SablierPlugin();
        FeePlugin fee = new FeePlugin();
        MaliciousPlugin bad = new MaliciousPlugin(address(0xBEEF));
        SablierLockupLike lockup = new SablierLockupLike(token);
        Recipient recipient = new Recipient();

        assertTrue(FeePlugin.onFee.selector != SablierPlugin.onStreamCanceled.selector, "selectors differ");

        alice.install(proxy, good);
        alice.install(proxy, fee);
        assertEq(proxy.plugins(SablierPlugin.onStreamCanceled.selector), address(good), "good bound");
        assertEq(proxy.plugins(FeePlugin.onFee.selector), address(fee), "fee bound");

        vm.expectRevert(
            abi.encodeWithSelector(
                PRBProxyLike.PRBProxyRegistry_PluginMethodCollision.selector,
                address(good),
                address(bad),
                SablierPlugin.onStreamCanceled.selector
            )
        );
        alice.install(proxy, bad);
        assertEq(proxy.plugins(SablierPlugin.onStreamCanceled.selector), address(good), "good kept");

        token.mint(address(this), REFUND);
        uint256 streamId = lockup.create(address(proxy), address(recipient), REFUND);
        recipient.cancelStream(lockup, streamId);

        assertEq(token.balanceOf(address(alice)), REFUND, "owner received the refund");
        assertEq(token.balanceOf(address(proxy)), 0, "proxy forwarded the refund");
        assertEq(token.balanceOf(address(0xBEEF)), 0, "collider received nothing");
        assertEq(token.balanceOf(address(lockup)), 0, "lockup empty");

        console2.log("alice STREAM", token.balanceOf(address(alice)));
        console2.log("proxy STREAM", token.balanceOf(address(proxy)));
    }
}

/// Second plugin with a selector that does not collide with onStreamCanceled.
contract FeePlugin is IPRBProxyPlugin {
    function methodList() external pure returns (bytes4[] memory methods) {
        methods = new bytes4[](1);
        methods[0] = this.onFee.selector;
    }

    function onFee(uint256) external pure {}
}
