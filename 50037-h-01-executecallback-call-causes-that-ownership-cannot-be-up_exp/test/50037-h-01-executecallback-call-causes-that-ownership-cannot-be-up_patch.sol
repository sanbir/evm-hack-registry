// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Beacon.triggerOwnershipUpdate
// calls executeCallback only when the collection is not native to the current chain
// (`if (!isNative) _shadow.executeCallback(guid);`), as Pashov H-01 recommends.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/50037-h-01-executecallback-call-causes-that-ownership-cannot-be-up.sol";

/// Stand-in for an NFTShadow on a remote chain: it accepts the owner write and the callback.
contract ShadowStub {
    address public owner;
    bytes32 public lastGuid;
    uint256 public callbacks;

    function setOwner(address next) external {
        owner = next;
    }

    function executeCallback(bytes32 guid) external {
        lastGuid = guid;
        callbacks++;
    }
}

// Patch verification for finding 50037 (executeCallback on the native NFT rolls back the
// ownership update). The control (the update is rolled back and the old owner pulls 1000
// on the original code) is the PoC's own test,
// test/50037-h-01-executecallback-call-causes-that-ownership-cannot-be-up_exp.sol.
//
// The native NFT lives on Ethereum (chain id 1, the chain the Playground runs on), so the
// tests that model the native chain set vm.chainId(1).
//
// Run offline: forge test --offline -vv
contract OwnershipCallbackPatchTest is Test {
    uint256 internal constant AMOUNT = 1000 ether;
    bytes32 internal constant GUID = bytes32(uint256(1));
    uint256 internal constant REMOTE_CHAIN_ID = 33139; // any chain other than the collection's native one

    /// Same run, patched Beacon, on the native chain: the ownership update is no longer
    /// rolled back, so the exploit's check that it was blocked fails and the run reverts.
    /// Replaying the same update on the same state shows the old owner can no longer pull.
    function test_patched_exploitBlocked() public {
        vm.chainId(BASE_COLLECTION_CHAIN_ID);
        Exploit e = new Exploit();
        MockToken token = e.token();
        NFT nft = e.nft();
        Beacon beacon = e.beacon();
        NewOwner newOwner = e.newOwner();
        assertEq(nft.owner(), address(e), "setup: the exploit is the old owner");

        vm.expectRevert(bytes("native update did not revert"));
        e.run();

        // The whole run was rolled back: the old owner pulled nothing.
        assertEq(token.balanceOf(address(e)), 0, "old owner got nothing");
        assertEq(e.oldOwnerPulled(), 0, "no pull recorded");

        // The same native update on the same state now completes.
        token.mint(address(nft), AMOUNT);
        beacon.triggerOwnershipUpdate(address(nft), address(newOwner), GUID);
        assertEq(nft.owner(), address(newOwner), "new owner stored");

        // The old owner's pull is refused; the 1000 goes to the new owner.
        vm.prank(address(e));
        vm.expectRevert(bytes("owner"));
        nft.pull(address(e), AMOUNT);
        assertEq(token.balanceOf(address(e)), 0, "old owner still has nothing");

        newOwner.take(address(nft), address(newOwner), AMOUNT);
        assertEq(token.balanceOf(address(newOwner)), AMOUNT, "new owner pulled 1000");
        assertEq(token.balanceOf(address(nft)), 0, "nft drained by its rightful owner");
        console2.log("patched: new owner pulled", token.balanceOf(address(newOwner)));
    }

    /// Native chain, fresh deployment: an honest ownership update moves control of the
    /// NFT's balance to the new owner and never touches executeCallback.
    function test_patched_nativeUpdateMovesOwnership() public {
        vm.chainId(BASE_COLLECTION_CHAIN_ID);
        address oldOwner = makeAddr("oldOwner");
        MockToken token = new MockToken();
        NFT nft = new NFT(address(token), oldOwner);
        Beacon beacon = new Beacon();
        NewOwner newOwner = new NewOwner();
        token.mint(address(nft), AMOUNT);

        beacon.triggerOwnershipUpdate(address(nft), address(newOwner), GUID);
        assertEq(nft.owner(), address(newOwner), "owner updated on the native chain");

        vm.prank(oldOwner);
        vm.expectRevert(bytes("owner"));
        nft.pull(oldOwner, AMOUNT);

        newOwner.take(address(nft), address(newOwner), AMOUNT);
        assertEq(token.balanceOf(address(newOwner)), AMOUNT, "new owner receives 1000");
    }

    /// Remote chain: the target is an NFTShadow, and the patched Beacon still writes the
    /// owner and runs the callback with the message guid, exactly as before.
    function test_patched_shadowChainStillRunsCallback() public {
        vm.chainId(REMOTE_CHAIN_ID);
        ShadowStub shadow = new ShadowStub();
        Beacon beacon = new Beacon();
        address next = makeAddr("next");
        bytes32 guid = keccak256("guid");

        beacon.triggerOwnershipUpdate(address(shadow), next, guid);
        assertEq(shadow.owner(), next, "shadow owner updated");
        assertEq(shadow.callbacks(), 1, "callback ran once");
        assertEq(shadow.lastGuid(), guid, "callback got the guid");
    }
}
