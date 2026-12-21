// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SimplexDiamond.diamondCut
// now requires the protocol admin, the AdminLib.validateOwner() check Burve shipped.
// Everything else is the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/55210-c-03-unrestricted-diamondcut-allows-unauthorized-facet-modif.sol";

// Patch verification for finding 55210 (unrestricted diamondCut).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/55210-c-03-unrestricted-diamondcut-allows-unauthorized-facet-modif_exp.sol.
//
// Run offline: forge test --offline -vv
contract UnrestrictedDiamondCutPatchTest is Test {
    // Same constant as the patched diamond. Stands in for AdminLib's stored owner.
    address constant ADMIN = 0x000000000000000000000000000000000000AD01;

    bytes4 constant DRAIN_SEL = bytes4(keccak256("drain(address,address)"));
    bytes4 constant TVL_SEL = bytes4(keccak256("tvl(address)"));

    /// Same attack, patched diamond: diamondCut reverts with "not owner", so the
    /// drain facet is never installed and the diamond keeps its 100e18.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        SimplexDiamond diamond = e.diamond();
        MockERC20 token = e.token();

        assertEq(diamond.diamondOwner(), address(e), "exploit is the bootstrap owner");
        assertEq(token.balanceOf(address(diamond)), e.TVL(), "setup: diamond holds 100e18");
        assertEq(diamond.facets(DRAIN_SEL), address(0), "setup: drain selector empty");
        assertEq(token.balanceOf(address(e)), 0, "setup: attacker holds nothing");

        vm.expectRevert(bytes("not owner"));
        e.run();

        assertEq(token.balanceOf(address(diamond)), e.TVL(), "diamond keeps 100e18");
        assertEq(token.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(e.stolen(), 0, "stolen stays 0");
        assertEq(diamond.facets(DRAIN_SEL), address(0), "drain facet not installed");
    }

    /// setFacet still accepts the bootstrap owner. diamondCut accepts only the
    /// protocol admin, and that cut still routes a view call.
    function test_patched_adminCutAndBootstrapStillWork() public {
        MockERC20 token = new MockERC20();
        ViewFacet viewImpl = new ViewFacet();
        SimplexDiamond diamond = new SimplexDiamond(address(this));

        // The bootstrap owner is not the cut admin.
        vm.expectRevert(bytes("not owner"));
        diamond.diamondCut(TVL_SEL, address(viewImpl));
        assertEq(diamond.facets(TVL_SEL), address(0), "stray cut did not stick");

        // A stranger is rejected too.
        vm.prank(address(0xBEEF));
        vm.expectRevert(bytes("not owner"));
        diamond.diamondCut(TVL_SEL, address(viewImpl));
        assertEq(diamond.facets(TVL_SEL), address(0), "stranger cut did not stick");

        // Honest bootstrap is unchanged.
        diamond.setFacet(TVL_SEL, address(viewImpl));
        assertEq(diamond.facets(TVL_SEL), address(viewImpl), "owner bootstrap installed the view");

        // The protocol admin can replace the facet.
        ViewFacet next = new ViewFacet();
        vm.prank(ADMIN);
        diamond.diamondCut(TVL_SEL, address(next));
        assertEq(diamond.facets(TVL_SEL), address(next), "admin replaced the facet");

        token.mint(address(diamond), 100 ether);
        (bool ok, bytes memory ret) = address(diamond).call(abi.encodeWithSelector(TVL_SEL, address(token)));
        assertTrue(ok, "tvl routed through the diamond");
        assertEq(abi.decode(ret, (uint256)), 100 ether, "view reports 100e18");
        assertEq(token.balanceOf(address(diamond)), 100 ether, "balance stays in the diamond");
    }
}
