// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PspStorage.storeSubscription and
// PspStorage.publish derive the subscription id with abi.encode instead of abi.encodePacked,
// the change API3 merged in api3dao/airnode PR #904. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/17619-publish-subscribe-protocol-users-are-vulnerable-to-a-denial.sol";

// Patch verification for finding 17619 (API3 PSP subscription id collision via encodePacked).
// The control (the collision blocks Alice's publish on the original code) is the PoC's own test,
// test/17619-publish-subscribe-protocol-users-are-vulnerable-to-a-denial_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding17619PatchTest is Test {
    uint256 internal constant FEE = 1000 ether;

    /// Same run, patched PspStorage: Eve's shifted bytes get their own id, so Alice's publish
    /// succeeds. The exploit's check that the publish reverted fails and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        PspStorage psp = e.psp();
        FeeToken token = e.token();
        Subscriber alice = e.alice();

        vm.expectRevert(bytes("publish succeeded"));
        e.run();

        // The run was rolled back as a whole: nothing minted, nothing escrowed, nothing stored.
        assertEq(token.balanceOf(address(psp)), 0, "no fee escrowed");
        assertEq(psp.pending(address(alice)), 0, "no pending fee");
        assertFalse(e.publishReverted(), "flag not set");

        // Replay the same steps outside run(): the honest publish is no longer blocked.
        token.mint(address(alice), FEE);
        alice.pullAndDeposit(token, psp, FEE);
        bytes32 eveId = e.eve().storeFor(psp, e.eveParameters(), e.eveConditions(), address(alice));
        bool published = alice.tryPublish(psp, e.aliceParameters(), e.aliceConditions());

        bytes32 aliceId = psp.encodedId(e.aliceParameters(), e.aliceConditions(), address(alice));
        assertTrue(published, "Alice's publish reverted");
        assertEq(eveId, psp.encodedId(e.eveParameters(), e.eveConditions(), address(alice)), "Eve's id is the encoded id");
        assertTrue(eveId != aliceId, "Eve's shifted bytes still collide with Alice's");
        assertEq(psp.pending(address(alice)), 0, "fee still pending");
        assertEq(psp.active(address(alice)), aliceId, "Alice's subscription not opened");
        assertEq(psp.storedParameters(eveId), e.eveParameters(), "Eve's record kept under her own id");
        assertEq(psp.storedConditions(eveId), e.eveConditions(), "Eve's conditions kept under her own id");

        console2.log("Eve's stored id (abi.encode)");
        console2.logBytes32(eveId);
        console2.log("Alice's opened id (abi.encode)");
        console2.logBytes32(aliceId);
    }

    /// storeSubscription still works: the id it returns is the abi.encode id, the record is
    /// stored under it, and a publish of exactly that subscription by its requester sees it.
    function test_patched_storeAndPublishUseOneId() public {
        FeeToken token = new FeeToken();
        PspStorage psp = new PspStorage(token);
        Subscriber requester = new Subscriber();
        Subscriber other = new Subscriber();
        bytes memory params = hex"6162";
        bytes memory conds = hex"63";

        bytes32 id = other.storeFor(psp, params, conds, address(requester));
        assertEq(id, psp.encodedId(params, conds, address(requester)), "store returns the encode id");
        (uint256 chainId_, address airnode_,,,, address requester_, bytes4 fulfill_) = psp.subscriptions(id);
        assertEq(chainId_, 1, "chainId");
        assertEq(airnode_, psp.airnode(), "airnode");
        assertEq(requester_, address(requester), "requester");
        assertEq(fulfill_, psp.fulfillFunctionId(), "fulfill selector");
        assertEq(psp.storedParameters(id), params, "parameters");
        assertEq(psp.storedConditions(id), conds, "conditions");

        // publish derives the same id as storeSubscription: the identical subscription is found.
        token.mint(address(requester), FEE);
        requester.pullAndDeposit(token, psp, FEE);
        assertFalse(requester.tryPublish(psp, params, conds), "publish must see the identical stored id");
        assertEq(psp.pending(address(requester)), FEE, "fee still pending");

        // Different bytes, including every one-byte shift between the two fields, open normally.
        assertTrue(requester.tryPublish(psp, hex"61", hex"6263"), "shifted layout is a fresh id");
        assertEq(psp.pending(address(requester)), 0, "fee consumed");
        assertEq(psp.active(address(requester)), psp.encodedId(hex"61", hex"6263", address(requester)), "active id");
        assertEq(token.balanceOf(address(psp)), FEE, "fee held by PspStorage");
    }
}
