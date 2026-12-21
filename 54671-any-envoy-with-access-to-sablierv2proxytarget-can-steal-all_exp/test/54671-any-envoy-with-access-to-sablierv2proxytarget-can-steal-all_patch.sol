// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SablierV2ProxyTarget
// calls the Permit2 immutable set in the constructor, the fix Sablier shipped in
// v2-periphery PR 102. The caller-supplied permit2 address is no longer read.
// SablierV2ProxyTargetFixed is unchanged.
import "../patch/src/test/54671-any-envoy-with-access-to-sablierv2proxytarget-can-steal-all.sol";

/// A Permit2 that pulls `amount` from `from` when that account has approved it.
/// The synthetic CanonicalPermit2 always reverts; this one is only for the
/// honest-path test, where the owner has actually approved the pinned contract.
contract HonestPermit2 is IPermit2 {
    function permit(address, PermitSingle calldata, bytes calldata) external {}

    function transferFrom(address from, address to, uint160 amount, address token) external {
        IERC20(token).transferFrom(from, to, amount);
    }
}

// Patch verification for finding 54671 (envoy-chosen permit2 on SablierV2ProxyTarget).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/54671-any-envoy-with-access-to-sablierv2proxytarget-can-steal-all_exp.sol.
//
// Run offline, from this folder:
// forge test --offline -vv
contract SablierEnvoyDrainPatchTest is Test {
    /// Same attack, patched target: the pinned Permit2 reverts the unsigned pull,
    /// so the proxy never approves the envoy's sablier and keeps its balance.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        e.token().mint(address(e.proxy()), 1000 ether);
        assertEq(e.token().balanceOf(address(e.proxy())), 1000 ether, "proxy funded");
        assertEq(e.token().balanceOf(address(this)), 0, "attacker starts empty");
        assertTrue(e.proxy().isEnvoy(address(e.envoy())), "envoy still set");
        assertFalse(e.proxy().isEnvoy(address(e.stranger())), "stranger still not an envoy");

        Stranger stranger = e.stranger();
        Envoy envoy = e.envoy();
        SablierV2ProxyTarget proxy = e.proxy();
        IPermit2 fake = e.fakePermit2();
        ISablier sablier = e.sablier();
        IERC20 token = e.token();
        bool strangerOpened = stranger.steal(proxy, fake, sablier, token, uint160(1000 ether), address(this));
        assertFalse(strangerOpened, "stranger opened the target");
        assertEq(token.balanceOf(address(proxy)), 1000 ether, "stranger moved funds");

        vm.expectRevert(bytes("owner signature required"));
        envoy.steal(proxy, fake, sablier, token, uint160(1000 ether), address(this));

        assertEq(token.balanceOf(address(proxy)), 1000 ether, "proxy keeps 1000");
        assertEq(token.balanceOf(address(this)), 0, "attacker received nothing");
        assertEq(token.allowance(address(proxy), address(sablier)), 0, "no allowance left");

        vm.expectRevert(bytes("owner signature required"));
        e.run();

        assertEq(e.token().balanceOf(address(e.proxy())), 1000 ether, "proxy keeps 1000 after run");
        assertEq(e.token().balanceOf(address(this)), 0, "attacker received nothing after run");
    }

    /// An envoy can still open a stream when the pinned Permit2 actually pulls
    /// the owner's tokens. A dummy address in the params is ignored. The proxy's
    /// pre-existing balance is not what funds the stream.
    function test_patched_ownerPullCreatesStream() public {
        AssetToken token = new AssetToken();
        HonestPermit2 pinned = new HonestPermit2();
        FakePermit2 dummy = new FakePermit2();
        FakeSablier sablier = new FakeSablier();
        address owner_ = address(0xA11CE);
        address envoy_ = address(0xE7707);
        address recipient = address(0xBEEF);
        SablierV2ProxyTarget target = new SablierV2ProxyTarget(owner_, envoy_, pinned);

        token.mint(address(target), 1000 ether);
        token.mint(owner_, 250 ether);
        vm.prank(owner_);
        token.approve(address(pinned), 250 ether);

        Permit2Params memory params = Permit2Params({
            permit2: dummy,
            permitSingle: PermitSingle({ token: address(token), amount: uint160(250 ether), expiration: 0, nonce: 0 }),
            signature: ""
        });

        vm.prank(envoy_);
        target.createStream(address(sablier), token, uint160(250 ether), params, recipient);

        assertEq(token.balanceOf(recipient), 250 ether, "recipient got the owner's tokens");
        assertEq(token.balanceOf(owner_), 0, "owner funded the pull");
        assertEq(token.balanceOf(address(target)), 1000 ether, "pre-existing proxy balance stays");
        assertEq(token.allowance(address(target), address(sablier)), 0, "stream spent the approval");
        assertEq(token.allowance(owner_, address(pinned)), 0, "permit2 spent the owner's approval");
    }
}
