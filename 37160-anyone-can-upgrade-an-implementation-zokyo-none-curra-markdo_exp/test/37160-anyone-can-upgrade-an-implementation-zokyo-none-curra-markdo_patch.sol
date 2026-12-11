// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ERC1967Factory.upgrade and
// ERC1967Factory.upgradeAndCall become internal, as Zokyo recommended and Curra resolved.
// The Exploit sends the same upgradeAndCall calldata as before (it reaches the old selector
// through IERC1967FactoryV1, because the patched factory no longer has it).
import "../patch/src/test/37160-anyone-can-upgrade-an-implementation-zokyo-none-curra-markdo.sol";

/// A factory built on the patched base, as in Curra: the upgrade functions are internal and
/// access is checked outside them, here by the inheriting contract against the stored admin.
contract AdminGatedFactory is ERC1967Factory {
    function adminUpgrade(address proxy, address implementation) external {
        require(msg.sender == adminOfProxy, "not admin");
        upgrade(proxy, implementation);
    }

    function adminUpgradeAndCall(address proxy, address implementation, bytes calldata data) external {
        require(msg.sender == adminOfProxy, "not admin");
        upgradeAndCall(proxy, implementation, data);
    }
}

/// An honest next implementation with the proxy's storage layout.
contract VaultLogicV2 {
    address public factory;
    address public implementation;
    Asset public token;

    function version() external pure returns (uint256) {
        return 2;
    }

    function pay(address to, uint256 amount) external {
        token.transfer(to, amount);
    }
}

// Patch verification for finding 37160 (anyone can upgrade an implementation).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/37160-anyone-can-upgrade-an-implementation-zokyo-none-curra-markdo_exp.sol.
//
// Run offline: forge test --offline -vv
contract AnyoneCanUpgradePatchTest is Test {
    address constant ADMIN = address(0xBEEF);

    /// Same attack, patched factory: upgradeAndCall hits no function and reverts, so the
    /// implementation is never replaced and the proxy keeps its 1000 tokens.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        Asset token = exploit.token();
        VaultProxy proxy = exploit.proxy();
        assertEq(token.balanceOf(address(proxy)), 1000 ether, "setup: proxy funded");
        assertEq(exploit.factory().adminOfProxy(), ADMIN, "setup: admin is 0xbeef");

        vm.expectRevert(bytes(""));
        exploit.run();

        assertEq(token.balanceOf(address(proxy)), 1000 ether, "proxy keeps its tokens");
        assertEq(token.balanceOf(address(exploit)), 0, "attacker got nothing");
        assertEq(proxy.implementation(), address(0), "implementation not replaced");
        assertEq(exploit.drained(), 0, "nothing recorded as drained");
    }

    /// No outside caller can reach either old public upgrade path on the plain factory.
    function test_patched_untrustedCallerCannotUpgrade() public {
        Asset token = new Asset();
        ERC1967Factory factory = new ERC1967Factory();
        VaultProxy proxy = new VaultProxy(address(factory), token);
        EvilLogic evil = new EvilLogic();
        factory.setAdmin(ADMIN);
        token.mint(address(proxy), 1000 ether);

        vm.startPrank(address(0xB0B));
        (bool ok1,) = address(factory).call(
            abi.encodeWithSignature("upgrade(address,address)", address(proxy), address(evil))
        );
        (bool ok2,) = address(factory).call(
            abi.encodeWithSignature(
                "upgradeAndCall(address,address,bytes)",
                address(proxy),
                address(evil),
                abi.encodeWithSelector(EvilLogic.drain.selector, address(0xB0B))
            )
        );
        vm.stopPrank();

        assertFalse(ok1, "upgrade is gone");
        assertFalse(ok2, "upgradeAndCall is gone");
        assertEq(proxy.implementation(), address(0), "implementation unchanged");
        assertEq(token.balanceOf(address(proxy)), 1000 ether, "tokens stay");
    }

    /// Access-checked code built on the patched factory still upgrades the proxy and calls
    /// the new implementation; a non-admin is rejected by that check.
    function test_patched_adminUpgradeStillWorks() public {
        Asset token = new Asset();
        AdminGatedFactory factory = new AdminGatedFactory();
        VaultProxy proxy = new VaultProxy(address(factory), token);
        VaultLogicV2 v2 = new VaultLogicV2();
        EvilLogic evil = new EvilLogic();
        factory.setAdmin(ADMIN);
        token.mint(address(proxy), 1000 ether);

        vm.prank(address(0xB0B));
        vm.expectRevert(bytes("not admin"));
        factory.adminUpgradeAndCall(
            address(proxy), address(evil), abi.encodeWithSelector(EvilLogic.drain.selector, address(0xB0B))
        );
        assertEq(proxy.implementation(), address(0), "non-admin blocked");

        vm.prank(ADMIN);
        factory.adminUpgrade(address(proxy), address(v2));
        assertEq(proxy.implementation(), address(v2), "admin upgraded");
        assertEq(VaultLogicV2(address(proxy)).version(), 2, "proxy runs v2");

        vm.prank(ADMIN);
        factory.adminUpgradeAndCall(
            address(proxy), address(v2), abi.encodeWithSelector(VaultLogicV2.pay.selector, address(0xA11CE), 10 ether)
        );
        assertEq(token.balanceOf(address(0xA11CE)), 10 ether, "admin's call executed through the proxy");
        assertEq(token.balanceOf(address(proxy)), 990 ether, "proxy balance reduced by the payout");
    }
}
