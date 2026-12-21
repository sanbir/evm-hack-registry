// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Plugin.take calls
// permitWitness, so the signature must name the recipient. That is the
// permitWitnessTransferFrom check Cantina recommended for SablierV2ProxyTarget.
// Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the attack it runs.
import {
    Exploit,
    MiniToken,
    Permit2,
    Plugin,
    UserProxy
} from "../patch/src/test/54669-any-plugins-using-permit2-can-steal-funds-with-frontrunning.sol";

// Patch verification for finding 54669 (Permit2 signature does not bind the recipient).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/54669-any-plugins-using-permit2-can-steal-funds-with-frontrunning_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding54669PatchTest is Test {
    function setUp() public {
        vm.etch(
            0x4e59b44847b379578588920cA78FbF26c0B4956C,
            hex"7fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffe03601600081602082378035828234f58015156039578182fd5b8082525050506014600cf3"
        );
    }

    /// Same attack, patched plugin: the PermitSingle signature omits the recipient,
    /// so permitWitness reverts and the signer keeps the 1000.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        e.mintVictim();
        assertEq(e.token().balanceOf(e.VICTIM()), 1000 ether, "victim funded");

        vm.expectRevert(Permit2.WitnessMismatch.selector);
        e.run();

        assertEq(e.token().balanceOf(e.VICTIM()), 1000 ether, "victim keeps 1000");
        assertEq(e.token().balanceOf(address(this)), 0, "front-runner received nothing");
        assertEq(e.attackerGot(), 0, "no pull recorded");
    }

    /// A signature that names the recipient still pays that recipient, and the
    /// same signature does not pay anyone else.
    function test_patched_signedRecipientIsPaid() public {
        uint256 key = 0xA11CE;
        address victim = vm.addr(key);
        address recipient = address(0xB0B);

        MiniToken token = new MiniToken();
        Permit2 permit2 = new Permit2();
        UserProxy proxy = new UserProxy();
        proxy.init(address(this));
        token.setMinter(address(this));
        token.mint(victim, 1000 ether);
        token.seedApproval(victim, address(permit2));
        Plugin plugin = new Plugin(permit2, token, victim);

        bytes memory sig = _witnessSig(permit2, address(token), address(proxy), recipient, key);

        vm.expectRevert(Permit2.WitnessMismatch.selector);
        proxy.execute(address(plugin), abi.encodeCall(Plugin.take, (address(this), sig)));
        assertEq(token.balanceOf(victim), 1000 ether, "wrong recipient did not pull");
        assertEq(token.balanceOf(address(this)), 0, "caller received nothing");

        proxy.execute(address(plugin), abi.encodeCall(Plugin.take, (recipient, sig)));
        assertEq(token.balanceOf(recipient), 1000 ether, "signed recipient paid");
        assertEq(token.balanceOf(victim), 0, "signer spent the 1000");
        assertEq(token.balanceOf(address(this)), 0, "caller still has nothing");
    }

    function _witnessSig(Permit2 permit2, address token, address spender, address recipient, uint256 key)
        internal
        view
        returns (bytes memory)
    {
        bytes32 details = keccak256(
            abi.encode(
                permit2.DETAILS_TYPEHASH(), token, uint160(1000 ether), uint48(type(uint48).max), uint48(0)
            )
        );
        bytes32 structHash = keccak256(
            abi.encode(permit2.WITNESS_TYPEHASH(), details, spender, recipient, type(uint256).max)
        );
        bytes32 digest = keccak256(abi.encodePacked(hex"1901", permit2.DOMAIN_SEPARATOR(), structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        return abi.encodePacked(r, s, v);
    }
}
