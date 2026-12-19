// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): execute() rejects a
// non-zero command value on swapExactTokensForTokens, the rule Arkis shipped in
// PR #271 (compliance refundEth / MismatchedEthValue). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/43794-native-tokens-may-be-drained-from-margin-accounts-via-lack-o.sol";

// Patch verification for finding 43794 (native tokens drained via lack of value validation).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/43794-native-tokens-may-be-drained-from-margin-accounts-via-lack-o_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding43794PatchTest is Test {
    address constant ATTACKER = 0x1111111111111111111111111111111111111111;

    /// Same attack, patched MarginAccount: execute reverts on the 10 ETH value
    /// attached to swapExactTokensForTokens, so the router never receives the ETH
    /// and the follow-up sweep pays the attacker nothing.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.deal(address(e.margin()), 10 ether);
        uint256 beforeBal = ATTACKER.balance;

        vm.expectRevert(bytes("MismatchedEthValue"));
        e.run();

        assertEq(ATTACKER.balance, beforeBal, "attacker gained nothing");
        assertEq(address(e.margin()).balance, 10 ether, "margin kept 10 ETH");
        assertEq(address(e.router()).balance, 0, "router received none");
    }

    /// An honest ERC-20 swap still goes through execute when the command value is 0.
    /// The router is called, the swap returns, and the 10 ETH stays in the margin account.
    function test_patched_erc20SwapWithZeroValueStillWorks() public {
        Router router = new Router();
        MarginAccount margin = new MarginAccount();
        vm.deal(address(margin), 10 ether);

        bytes memory payload = abi.encodeWithSelector(
            Router.swapExactTokensForTokens.selector,
            uint256(1),
            uint256(0),
            new address[](0),
            address(margin),
            block.timestamp
        );
        Command memory cmd = Command({target: address(router), value: 0, data: payload});
        Command[] memory cmds = new Command[](1);
        cmds[0] = cmd;
        margin.execute(cmd, abi.encode(cmds));

        assertEq(address(margin).balance, 10 ether, "margin kept 10 ETH");
        assertEq(address(router).balance, 0, "router received none");
    }
}
