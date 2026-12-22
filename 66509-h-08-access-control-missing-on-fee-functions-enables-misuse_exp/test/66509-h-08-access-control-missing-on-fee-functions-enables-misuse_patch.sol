// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FeeCollector's two claim
// functions are restricted to a fee manager, and the fee type of a claim must equal the
// fee type the fee manager bound to that target. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import {Exploit, CrvUsd, VeSink, FeeSource, FeeCollector} from
    "../patch/src/test/66509-h-08-access-control-missing-on-fee-functions-enables-misuse.sol";

// Patch verification for finding 66509 (Regnum Aurum H-08).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/66509-h-08-access-control-missing-on-fee-functions-enables-misuse_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66509PatchTest is Test {
    uint256 constant FEES = 100_000 ether;

    /// Same attack, patched collector: the ROYALTY_FEE claim reverts, so the 100,000
    /// crvUSD stay with the NFT fee source and veRAAC receives nothing.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        CrvUsd token = e.token();
        assertEq(token.balanceOf(address(e.source())), FEES, "setup: source holds the fees");

        vm.expectRevert(bytes("fee type"));
        e.run();

        assertEq(token.balanceOf(address(e.ve())), 0, "veRAAC received nothing");
        assertEq(token.balanceOf(address(e.corp())), 0, "corp untouched");
        assertEq(token.balanceOf(address(e.source())), FEES, "source keeps the 100000 crvUSD");
    }

    function _deploy() internal returns (CrvUsd token, FeeSource source, FeeCollector collector, address corp, address ve) {
        token = new CrvUsd();
        source = new FeeSource();
        corp = address(new VeSink());
        ve = address(new VeSink());
        collector = new FeeCollector(token, corp, ve); // this test is the fee manager
        collector.whitelist(address(source));
        token.mint(address(source), FEES);
        source.approve(token, address(collector), FEES);
    }

    /// Only the fee manager can claim or bind fee types: a stranger's claim reverts, with
    /// either fee type, and a stranger cannot rebind the target to ROYALTY_FEE.
    function test_patched_strangerCannotClaim() public {
        (CrvUsd token, FeeSource source, FeeCollector collector,,) = _deploy();
        collector.setTargetFeeType(address(source), collector.CORP_REVENUE());
        bytes32 royalty = collector.ROYALTY_FEE();
        bytes32 corpRevenue = collector.CORP_REVENUE();

        vm.startPrank(address(0xBEEF));
        vm.expectRevert(bytes("fee manager"));
        collector.claimNFTUnderlying(address(token), address(source), FEES, royalty);
        vm.expectRevert(bytes("fee manager"));
        collector.claimNFTUnderlying(address(token), address(source), FEES, corpRevenue);
        vm.expectRevert(bytes("fee manager"));
        collector.claimCollectorRewards(address(token), address(source), royalty);
        vm.expectRevert(bytes("fee manager"));
        collector.setTargetFeeType(address(source), royalty);
        vm.stopPrank();

        assertEq(token.balanceOf(address(source)), FEES, "source untouched");
    }

    /// The honest flow still works: the fee manager binds the NFT source to CORP_REVENUE,
    /// a ROYALTY_FEE claim on it is rejected, and the CORP_REVENUE claim pays the corp.
    function test_patched_feeManagerClaimPaysCorp() public {
        (CrvUsd token, FeeSource source, FeeCollector collector, address corp, address ve) = _deploy();
        collector.setTargetFeeType(address(source), collector.CORP_REVENUE());

        bytes32 royalty = collector.ROYALTY_FEE();
        vm.expectRevert(bytes("fee type"));
        collector.claimNFTUnderlying(address(token), address(source), FEES, royalty);

        assertTrue(collector.claimNFTUnderlying(address(token), address(source), FEES, collector.CORP_REVENUE()));
        assertEq(token.balanceOf(corp), FEES, "corp received 100000");
        assertEq(token.balanceOf(ve), 0, "veRAAC received 0");
        assertEq(token.balanceOf(address(source)), 0, "source claimed");
    }

    /// A target bound to ROYALTY_FEE still pays veRAAC through claimCollectorRewards.
    function test_patched_royaltyTargetPaysVe() public {
        (CrvUsd token, FeeSource source, FeeCollector collector, address corp, address ve) = _deploy();
        collector.setTargetFeeType(address(source), collector.ROYALTY_FEE());

        assertTrue(collector.claimCollectorRewards(address(token), address(source), collector.ROYALTY_FEE()));
        assertEq(token.balanceOf(ve), FEES, "veRAAC received 100000");
        assertEq(token.balanceOf(corp), 0, "corp received 0");
    }
}
