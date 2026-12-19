// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
import {Exploit, HoneyBox, HoneyJar, Gatekeeper, IERC721Receiver} from "../patch/src/test/20530-c-02-reentrancy-allows-any-user-allowed-even-one-free-honeyj.sol";

/// @dev Accepts the HoneyJar and does not call back into HoneyBox.
contract HonestJarReceiver is IERC721Receiver {
    function onERC721Received(address, address, uint256, bytes calldata) external pure returns (bytes4) {
        return 0x150b7a02;
    }

    function claim(HoneyBox box, uint256 bundleId, uint32 gateId, uint32 amount, bytes32[] calldata proof)
        external
        returns (uint256)
    {
        return box.claim(bundleId, gateId, amount, proof);
    }
}

/// @dev Same callback shape as Exploit: re-enter `claim` until `cap` jars exist.
contract GreedyClaimer is IERC721Receiver {
    HoneyJar internal jar;
    HoneyBox internal box;
    uint256 internal bundleId;
    uint32 internal gateId;
    uint32 internal ask;
    uint32 internal cap;
    bytes32[] internal proof;

    function onERC721Received(address, address, uint256, bytes calldata) external returns (bytes4) {
        if (jar.totalMinted() < cap) {
            box.claim(bundleId, gateId, ask, proof);
        }
        return 0x150b7a02;
    }

    function go(
        HoneyJar jar_,
        HoneyBox box_,
        uint256 bundleId_,
        uint32 gateId_,
        uint32 ask_,
        uint32 cap_,
        bytes32[] calldata proof_
    ) external returns (uint256) {
        jar = jar_;
        box = box_;
        bundleId = bundleId_;
        gateId = gateId_;
        ask = ask_;
        cap = cap_;
        delete proof;
        for (uint256 i; i < proof_.length; ++i) {
            proof.push(proof_[i]);
        }
        box.claim(bundleId_, gateId_, ask_, proof);
        return jar.balanceOf(address(this));
    }
}

// Patch verification for finding 20530 (reentrancy in HoneyBox.claim).
// The control (the attack mints all 10 jars on the original code) is the PoC's
// own test, test/20530-c-02-reentrancy-allows-any-user-allowed-even-one-free-honeyj_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract Finding20530PatchTest is Test {
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        HoneyJar jar = e.honeyJar();
        HoneyBox box = e.vuln();
        Gatekeeper gk = e.gatekeeper();

        vm.expectRevert(bytes("did not mint full supply"));
        e.run();

        emit log_named_uint("balance after reverted run", jar.balanceOf(address(e)));
        emit log_named_uint("total minted", jar.totalMinted());
        emit log_named_uint("claimed", box.claimed(1));
        emit log_named_uint("gate claimed", gk.claimedForGate(1, 0));

        assertEq(jar.balanceOf(address(e)), 0, "attacker holds no HoneyJar");
        assertEq(jar.totalMinted(), 0, "nothing stayed minted");
        assertEq(box.claimed(1), 0, "claimed rolled back");
        assertEq(uint256(gk.claimedForGate(1, 0)), 0, "gate record rolled back");
    }

    function test_patched_claimsStayWithinTheGate() public {
        HoneyJar jar = new HoneyJar();
        Gatekeeper gk = new Gatekeeper();
        HoneyBox box = new HoneyBox(jar, gk, 10);
        jar.setHoneyBox(address(box));
        bytes32[] memory proof = new bytes32[](1);
        proof[0] = bytes32(uint256(1));

        address user = makeAddr("user");
        gk.addGate(1, 0, 1);
        vm.prank(user);
        uint256 got = box.claim(1, 0, 1, proof);
        emit log_named_uint("honest minted", got);
        assertEq(got, 1, "honest claim mints the one entitled jar");
        assertEq(jar.balanceOf(user), 1);
        assertEq(jar.totalMinted(), 1);
        assertEq(box.claimed(1), 1);
        assertEq(uint256(gk.claimedForGate(1, 0)), 1);

        vm.prank(user);
        assertEq(box.claim(1, 0, 1, proof), 0, "spent gate mints nothing");
        assertEq(jar.balanceOf(user), 1);

        gk.addGate(1, 1, 3);
        vm.prank(user);
        assertEq(box.claim(1, 1, 3, proof), 3, "a fresh gate mints its allowance in one call");
        assertEq(jar.balanceOf(user), 4);
        assertEq(jar.totalMinted(), 4);
        assertEq(box.claimed(1), 4);

        HonestJarReceiver wallet = new HonestJarReceiver();
        gk.addGate(1, 2, 2);
        assertEq(wallet.claim(box, 1, 2, 2, proof), 2, "contract wallet still receives its jars");
        assertEq(jar.balanceOf(address(wallet)), 2);
        assertEq(jar.totalMinted(), 6);

        GreedyClaimer greedy = new GreedyClaimer();
        gk.addGate(1, 3, 1);
        uint256 taken = greedy.go(jar, box, 1, 3, 1, 10, proof);
        emit log_named_uint("greedy balance", taken);
        emit log_named_uint("total minted after greedy", jar.totalMinted());
        assertEq(taken, 1, "re-entering claim mints the entitlement, not the cap of 10");
        assertEq(jar.balanceOf(address(greedy)), 1);
        assertEq(jar.totalMinted(), 7);
        assertEq(uint256(gk.claimedForGate(1, 3)), 1);
        assertEq(box.claimed(1), 7);
    }
}
