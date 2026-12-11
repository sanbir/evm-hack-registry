// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {
    Exploit,
    ZKPToken,
    Safe,
    EIP173Proxy,
    RealityModule,
    RealityOracle,
    IOracle,
    Vault,
    Drainer
} from "../patch/src/test/2026-08-ZKPantherGovernanceUpgrade.sol";

// Patched ZKPanther governance takeover: the RealityModule stays disabled unless its
// avatar (the Safe, i.e. governance) switches it on for an active proposal.
// Control (original code): test/2026-08-ZKPantherGovernanceUpgrade_exp.sol.
contract ZKPantherGovernanceUpgradePatchTest is Test {
    address internal constant ATTACKER = 0x7dB4cFea07042ca13a8E26cC90BbB59982Fe95B6;
    uint256 internal constant STOLEN_ZKP = 5_124_773_626006184526790998;
    bytes32 internal constant IMPL_SLOT = 0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc;

    function _impl(address proxy) internal view returns (address) {
        return address(uint160(uint256(vm.load(proxy, IMPL_SLOT))));
    }

    // Same Exploit contract, same run(): the unopposed "yes" still lands, but the idle
    // module refuses to execute, so the Safe never upgrades the proxy and no ZKP moves.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        vm.expectRevert(bytes("module disabled"));
        exp.run();

        // run() reverted as a whole: nothing was deployed, nothing reached the attacker.
        assertEq(address(exp.zkp()), address(0), "run() state should be rolled back");
        assertEq(address(exp.proxy()), address(0), "run() state should be rolled back");
    }

    // The same attack step by step on a stand-alone deployment: the proxy keeps its
    // implementation and all 5,124,773.626 ZKP; the attacker cannot switch the module on.
    function test_patched_attackerCannotEnableOrExecute() public {
        (ZKPToken zkp,, EIP173Proxy proxy, RealityOracle oracle, RealityModule module, Vault vault) = _deploy();

        Drainer drainer = new Drainer();
        bytes memory drainData = abi.encodeWithSelector(Drainer.drain.selector, ATTACKER, address(zkp));
        bytes memory execData =
            abi.encodeWithSelector(EIP173Proxy.upgradeToAndCall.selector, address(drainer), drainData);
        (string memory pid, bytes32[] memory hashes) = _propose(module, oracle, address(proxy), execData, "zkp-reexploit");

        vm.startPrank(ATTACKER);
        vm.expectRevert(bytes("only avatar"));
        module.setEnabled(true);
        vm.expectRevert(bytes("module disabled"));
        module.executeProposalWithIndex(pid, hashes, address(proxy), 0, execData, 0, 0);
        vm.stopPrank();

        assertEq(zkp.balanceOf(address(proxy)), STOLEN_ZKP, "proxy must keep its ZKP");
        assertEq(zkp.balanceOf(ATTACKER), 0, "attacker must get nothing");
        assertEq(_impl(address(proxy)), address(vault), "implementation must be unchanged");
        assertFalse(module.enabled());
    }

    // Honest governance: the Safe switches the module on for an active proposal, the
    // approved proposal executes as the Safe (a benign upgrade), then governance switches
    // the module off again and further execution is refused.
    function test_patched_enabledGovernanceStillExecutes() public {
        (ZKPToken zkp, Safe safe, EIP173Proxy proxy, RealityOracle oracle, RealityModule module,) = _deploy();

        Vault newVault = new Vault();
        bytes memory execData = abi.encodeWithSelector(EIP173Proxy.upgradeTo.selector, address(newVault));
        (string memory pid, bytes32[] memory hashes) = _propose(module, oracle, address(proxy), execData, "pip-upgrade");

        vm.prank(address(safe));
        module.setEnabled(true);
        assertTrue(module.enabled());

        module.executeProposalWithIndex(pid, hashes, address(proxy), 0, execData, 0, 0);
        assertEq(_impl(address(proxy)), address(newVault), "approved upgrade must execute");
        assertTrue(Vault(address(proxy)).ping(), "proxy serves the new implementation");
        assertEq(zkp.balanceOf(address(proxy)), STOLEN_ZKP, "funds untouched by a benign upgrade");

        // Season over: governance switches the module off again.
        vm.prank(address(safe));
        module.setEnabled(false);
        Vault v3 = new Vault();
        bytes memory exec2 = abi.encodeWithSelector(EIP173Proxy.upgradeTo.selector, address(v3));
        (string memory pid2, bytes32[] memory hashes2) = _propose(module, oracle, address(proxy), exec2, "late");
        vm.expectRevert(bytes("module disabled"));
        module.executeProposalWithIndex(pid2, hashes2, address(proxy), 0, exec2, 0, 0);
        assertEq(_impl(address(proxy)), address(newVault));
    }

    function _deploy()
        internal
        returns (ZKPToken zkp, Safe safe, EIP173Proxy proxy, RealityOracle oracle, RealityModule module, Vault vault)
    {
        zkp = new ZKPToken();
        safe = new Safe();
        vault = new Vault();
        proxy = new EIP173Proxy(address(safe), address(vault));
        zkp.mint(address(proxy), STOLEN_ZKP);
        oracle = new RealityOracle();
        module = new RealityModule(address(safe), IOracle(address(oracle)), 0.5 ether, 0);
        safe.enableModule(address(module));
    }

    function _propose(
        RealityModule module,
        RealityOracle oracle,
        address to,
        bytes memory data,
        string memory pid
    ) internal returns (string memory, bytes32[] memory hashes) {
        hashes = new bytes32[](1);
        hashes[0] = module.getTransactionHash(to, 0, data, 0, 0);
        module.addProposal(pid, hashes);
        bytes32 qid = module.questionIds(keccak256(bytes(module.buildQuestion(pid, hashes))));
        oracle.submitAnswer(qid, 0.5 ether); // unopposed "yes" with a 0.5 ETH bond
        return (pid, hashes);
    }
}
