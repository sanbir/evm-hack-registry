// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CheckpointingFacet.execBottomUpMsgs
// adds msgs[i].value to totalValue for every message, Call included, as Recall/IPC shipped in
// consensus-shipyard/ipc#1353. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the run it performs.
import "../patch/src/test/65089-h-02-xnet-call-messages-with-value-0-lead-to-inflated-circul.sol";

// Patch verification for finding 65089 (Recall H-02: Call value skipped in the bottom-up
// circSupply debit). The control (5000 left unbacked on the original code) is the PoC's own
// test, test/65089-h-02-xnet-call-messages-with-value-0-lead-to-inflated-circul_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding65089PatchTest is Test {
    uint256 internal constant SUPPLY = 1_000_000 ether;
    uint256 internal constant VALUE = 5_000 ether;
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same run, patched facet: the 5000 Call value is debited from the source subnet, so the
    /// exploit's check that circSupplyA is still 1,000,000 fails and nothing is marked unbacked.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        CheckpointingFacet gateway = exp.gateway();
        Erc20 ipc = exp.ipc();

        vm.expectRevert(bytes("circA"));
        exp.run();

        // The run was rolled back: no UNBACKED marked, supplies and tokens untouched.
        assertEq(exp.marker().balanceOf(SINK), 0, "nothing unbacked");
        assertEq(gateway.circSupplyA(), SUPPLY, "source supply untouched by the reverted run");
        assertEq(gateway.circSupplyB(), 0, "destination supply untouched");
        assertEq(ipc.balanceOf(address(gateway)), SUPPLY, "gateway keeps its 1,000,000 IPC");

        // The same Call envelope, applied on the patched facet, keeps the books balanced.
        IpcEnvelope[] memory msgs = new IpcEnvelope[](1);
        msgs[0] = IpcEnvelope({kind: IpcMsgKind.Call, recipient: address(this), value: VALUE});
        gateway.execBottomUpMsgs(msgs);

        uint256 circ = gateway.circSupplyA() + gateway.circSupplyB();
        uint256 backing = ipc.balanceOf(address(gateway)) + ipc.balanceOf(address(this));
        assertEq(gateway.totalValueAccounted(), VALUE, "Call value debited");
        assertEq(gateway.circSupplyA(), SUPPLY - VALUE, "source supply 995,000");
        assertEq(gateway.circSupplyB(), VALUE, "destination supply 5000");
        assertEq(ipc.balanceOf(address(this)), VALUE, "recipient paid 5000");
        assertEq(circ, backing, "supplies equal tokens: nothing unbacked");
        console2.log("patched circSupplyA", gateway.circSupplyA());
        console2.log("patched circ - backing", circ - backing);
    }

    /// The patched facet still executes honest batches: Transfer values are debited as before,
    /// several funded Calls are debited in full and paid out, and a batch worth more than the
    /// subnet's circulating supply still reverts with NotEnoughSubnetCircSupply.
    function test_patched_batchesDebitEveryMessageValue() public {
        Erc20 ipc = new Erc20("IPC");
        CheckpointingFacet gateway = new CheckpointingFacet(ipc, SUPPLY);
        ipc.mint(address(gateway), SUPPLY);
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");

        // Transfer + Result: debited exactly as on the original code.
        IpcEnvelope[] memory plain = new IpcEnvelope[](2);
        plain[0] = IpcEnvelope({kind: IpcMsgKind.Transfer, recipient: alice, value: 100 ether});
        plain[1] = IpcEnvelope({kind: IpcMsgKind.Result, recipient: alice, value: 0});
        gateway.execBottomUpMsgs(plain);
        assertEq(gateway.totalValueAccounted(), 100 ether, "transfer value debited");
        assertEq(gateway.circSupplyA(), SUPPLY - 100 ether, "source supply after transfer");

        // Two funded Calls and a zero-value Call: all debited, both funded ones paid.
        IpcEnvelope[] memory calls = new IpcEnvelope[](3);
        calls[0] = IpcEnvelope({kind: IpcMsgKind.Call, recipient: alice, value: 2_000 ether});
        calls[1] = IpcEnvelope({kind: IpcMsgKind.Call, recipient: bob, value: 3_000 ether});
        calls[2] = IpcEnvelope({kind: IpcMsgKind.Call, recipient: bob, value: 0});
        gateway.execBottomUpMsgs(calls);
        assertEq(gateway.totalValueAccounted(), 5_000 ether, "both call values debited");
        assertEq(gateway.circSupplyA(), SUPPLY - 5_100 ether, "source supply after calls");
        assertEq(gateway.circSupplyB(), 5_000 ether, "destination credited");
        assertEq(ipc.balanceOf(alice), 2_000 ether, "alice paid");
        assertEq(ipc.balanceOf(bob), 3_000 ether, "bob paid");
        assertEq(ipc.balanceOf(address(gateway)), SUPPLY - 5_000 ether, "gateway paid out the 5000");

        // A Call worth more than what is left in circulation is now refused.
        IpcEnvelope[] memory tooMuch = new IpcEnvelope[](1);
        tooMuch[0] = IpcEnvelope({kind: IpcMsgKind.Call, recipient: alice, value: SUPPLY});
        vm.expectRevert(NotEnoughSubnetCircSupply.selector);
        gateway.execBottomUpMsgs(tooMuch);
    }
}
