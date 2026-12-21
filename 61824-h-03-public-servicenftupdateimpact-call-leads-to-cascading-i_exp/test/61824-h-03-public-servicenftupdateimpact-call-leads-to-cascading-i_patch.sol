// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): updateImpact is internal,
// the mitigation Code4rena recommended for Virtuals H-03. The Exploit still sends the
// same updateImpact(uint256,uint256) calldata through IServiceNftV1, because the
// patched contract no longer declares that function as public.
import "../patch/src/test/61824-h-03-public-servicenftupdateimpact-call-leads-to-cascading-i.sol";

/// Models the protocol mint path: only this contract's own code records an impact,
/// through the now-internal updateImpact.
contract MintingServiceNft is ServiceNft {
    constructor(RewardToken r) ServiceNft(r) {}

    function mintImpact(uint256 virtualId, uint256 proposalId) external {
        require(msg.sender == admin);
        updateImpact(virtualId, proposalId);
    }
}

// Patch verification for finding 61824 (public ServiceNft.updateImpact).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61824-h-03-public-servicenftupdateimpact-call-leads-to-cascading-i_exp.sol.
//
// Run offline: forge test --offline -vv
contract Virtuals61824PatchTest is Test {
    /// Same attack, patched ServiceNft: the first updateImpact call hits no public
    /// function and reverts, so the recorded impact is never rewritten and no reward
    /// is minted.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        ServiceNft service = exploit.service();
        RewardToken reward = exploit.reward();

        vm.expectRevert(bytes(""));
        exploit.run();

        assertEq(service.getImpact(9), 0, "dataset impact not recorded or rewritten");
        assertEq(service.getImpact(101), 0, "proposal impact not recorded or rewritten");
        assertEq(reward.balanceOf(address(exploit)), 0, "no reward minted");
        assertEq(exploit.baselineImpact(), 0, "run never stored a baseline");
        assertEq(exploit.attackerImpact(), 0, "run never stored a rewritten impact");
    }

    /// An untrusted caller cannot reach the old public selector either.
    function test_patched_untrustedCallerCannotUpdateImpact() public {
        RewardToken reward = new RewardToken();
        MintingServiceNft service = new MintingServiceNft(reward);
        service.setDatasetImpactWeight(2000);
        service.configure(101, 9, 100, address(0xA11CE));
        service.mintImpact(1, 101);
        assertEq(service.getImpact(9), 20, "setup: baseline impact");

        service.setDatasetImpactWeight(9000);
        vm.prank(address(0xB0B));
        (bool ok,) = address(service).call(
            abi.encodeWithSignature("updateImpact(uint256,uint256)", uint256(1), uint256(101))
        );
        assertFalse(ok, "old public updateImpact is gone");
        assertEq(service.getImpact(9), 20, "historic dataset impact unchanged");
        assertEq(service.getImpact(101), 80, "historic proposal impact unchanged");
    }

    /// The mint path still records the split at the current weight, a later weight
    /// change does not rewrite that record, and a claim pays the stored impact.
    function test_patched_mintAndClaimStillWork() public {
        RewardToken reward = new RewardToken();
        MintingServiceNft service = new MintingServiceNft(reward);
        address owner = address(0xA11CE);

        service.setDatasetImpactWeight(2000);
        service.configure(101, 9, 100, owner);
        service.mintImpact(1, 101);
        assertEq(service.getImpact(9), 20, "dataset share at 20 percent");
        assertEq(service.getImpact(101), 80, "proposal keeps the remainder");

        service.setDatasetImpactWeight(9000);
        assertEq(service.getImpact(9), 20, "weight change does not rewrite history");

        vm.prank(address(0xB0B));
        vm.expectRevert();
        service.mintImpact(1, 101);

        service.claimDataset(9);
        assertEq(reward.balanceOf(owner), 20, "claim pays the recorded 20");
        assertEq(reward.balanceOf(address(this)), 0, "claimer is not paid");
    }
}
