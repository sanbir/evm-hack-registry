// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import {Exploit, SbFunction} from "../patch/src/test/47981-unchecked-fund-provision-ottersec-none-switchboard-evm-pdf.sol";

/// Honest forward target: records the call, the ETH attached and the EIP-2771 `from` appended to the calldata.
contract ForwardTarget {
    uint256 public lastX;
    uint256 public lastValue;
    address public lastFrom;
    uint256 public calls;

    function ping(uint256 x) external payable {
        lastX = x;
        lastValue = msg.value;
        lastFrom = address(bytes20(msg.data[msg.data.length - 20:]));
        calls++;
    }
}

/// The control (attack succeeds on the original code) is the PoC's own
/// test_exploit_creditsSinkWithZeroPaid in 47981-...-pdf_exp.sol.
contract UncheckedFundProvisionPatchTest is Test {
    address internal constant SINK = 0x0000000000000000000000000000000000000eE1;
    uint256 internal constant N = 5 ether;

    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        SbFunction sb = e.sb();
        vm.deal(address(sb), N);
        uint256 sinkBefore = SINK.balance;

        // Same attack: forward with transaction.value = 5 ETH and msg.value = 0.
        // The patched forward sends 0, so the exploit's own check fails.
        vm.expectRevert(bytes("sink was not credited N"));
        e.run();

        assertEq(address(sb).balance, N, "treasury must keep its 5 ETH");
        assertEq(SINK.balance, sinkBefore, "sink must not be credited");
        assertEq(e.credited(), 0, "nothing credited");
    }

    function test_patched_forwardStillRelaysCalls() public {
        SbFunction sb = new SbFunction();
        vm.deal(address(sb), N);
        ForwardTarget target = new ForwardTarget();
        address alice = makeAddr("alice");

        SbFunction.Transaction[] memory txs = new SbFunction.Transaction[](2);
        txs[0] = SbFunction.Transaction({
            to: address(target), value: 0, data: abi.encodeCall(ForwardTarget.ping, (42)), from: alice
        });
        // A request that asks for ETH is still relayed, but no ETH moves with it.
        txs[1] = SbFunction.Transaction({
            to: address(target), value: 1 ether, data: abi.encodeCall(ForwardTarget.ping, (7)), from: alice
        });
        bytes[] memory signatures = new bytes[](2);

        sb.forward(txs, signatures);

        assertEq(target.calls(), 2, "both calls relayed");
        assertEq(target.lastX(), 7, "calldata relayed");
        assertEq(target.lastFrom(), alice, "EIP-2771 sender appended");
        assertEq(target.lastValue(), 0, "no ETH forwarded");
        assertEq(address(target).balance, 0, "target received no ETH");
        assertEq(address(sb).balance, N, "treasury untouched");
    }

    function test_patched_failedCallStillReverts() public {
        SbFunction sb = new SbFunction();
        SbFunction.Transaction[] memory txs = new SbFunction.Transaction[](1);
        // ForwardTarget has no fallback: an unknown selector fails, and forward bubbles it up.
        txs[0] = SbFunction.Transaction({
            to: address(new ForwardTarget()), value: 0, data: hex"deadbeef", from: address(this)
        });
        vm.expectRevert(bytes("forward failed"));
        sb.forward(txs, new bytes[](1));
    }
}
