// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): claimRefund() no longer
// defaults `receiver` to the caller, so a refund whose wallet is not a 20-byte EVM
// address can only be claimed by a bot, and the tokens go to the authorized caller.
// This is the fix DODO shipped in Skyewwww/omni-chain-contracts PR 24 (commit 928d1e4).
// Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/58582-h-5-unauthorized-claim-of-non-evm-chain-refunds-in-claimrefu.sol";

// Patch verification for finding 58582 (unauthorized claim of non-EVM refunds).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/58582-h-5-unauthorized-claim-of-non-evm-chain-refunds-in-claimrefu_exp.sol.
//
// Run offline: forge test --offline -vv
contract ClaimRefundAuthPatchTest is Test {
    bytes internal constant BTC_ADDR = "bc1qxy2kgdygjrsqtzq2n0yrf2493p83kkfjhx0wlh";

    /// Same attack, patched gateway: the non-bot Exploit's claim of the Bitcoin-bound
    /// refund reverts, and the refund stays in the gateway for the bots to deliver.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MockERC20 token = exploit.token();
        GatewayCrossChain gateway = exploit.gateway();
        bytes32 id = exploit.refundId();
        assertEq(token.balanceOf(address(gateway)), 10_000 ether, "setup: refund funded");

        vm.expectRevert(bytes("INVALID_CALLER"));
        exploit.run();

        assertEq(token.balanceOf(address(gateway)), 10_000 ether, "refund still in the gateway");
        assertEq(token.balanceOf(address(exploit)), 0, "attacker got nothing");
        assertEq(exploit.stolen(), 0, "nothing stolen");
        (bytes32 storedId,, uint256 storedAmount, bytes memory wallet) = gateway.refundInfos(id);
        assertEq(storedId, id, "refund record kept");
        assertEq(storedAmount, 10_000 ether, "refund amount kept");
        assertEq(wallet, BTC_ADDR, "Bitcoin wallet kept");

        // Any other non-bot caller is rejected the same way.
        vm.prank(address(0x999));
        vm.expectRevert(bytes("INVALID_CALLER"));
        gateway.claimRefund(id);
    }

    /// Non-EVM refunds still work through the intended path: a refund bot claims the
    /// Bitcoin-bound refund and receives the tokens to deliver off-chain.
    function test_patched_botClaimsNonEvmRefund() public {
        MockERC20 token = new MockERC20("T");
        GatewayCrossChain gateway = new GatewayCrossChain();
        address bot = address(0xB07);
        gateway.setBot(bot, true);
        bytes32 id = keccak256("btc-refund");
        uint256 amount = 100 ether;
        token.mint(address(this), amount);
        token.approve(address(gateway), amount);
        gateway.seedRefund(id, address(token), amount, BTC_ADDR);

        vm.prank(bot);
        gateway.claimRefund(id);

        assertEq(token.balanceOf(bot), amount, "bot receives the non-EVM refund");
        assertEq(token.balanceOf(address(gateway)), 0, "gateway paid out");
        (bytes32 storedId,,,) = gateway.refundInfos(id);
        assertEq(storedId, bytes32(0), "record deleted");

        vm.prank(bot);
        vm.expectRevert(bytes("no refund"));
        gateway.claimRefund(id);
    }

    /// EVM refunds are unchanged: a stranger is rejected, the owner of the 20-byte
    /// wallet claims and is paid.
    function test_patched_evmUserClaimsOwnRefund() public {
        MockERC20 token = new MockERC20("T");
        GatewayCrossChain gateway = new GatewayCrossChain();
        address user = address(0xBEEF);
        bytes32 id = keccak256("evm-refund");
        uint256 amount = 100 ether;
        token.mint(address(this), amount);
        token.approve(address(gateway), amount);
        gateway.seedRefund(id, address(token), amount, abi.encodePacked(user));

        vm.prank(address(0x999));
        vm.expectRevert(bytes("INVALID_CALLER"));
        gateway.claimRefund(id);

        vm.prank(user);
        gateway.claimRefund(id);
        assertEq(token.balanceOf(user), amount, "EVM user receives the refund");
        assertEq(token.balanceOf(address(gateway)), 0, "gateway paid out");
    }
}
