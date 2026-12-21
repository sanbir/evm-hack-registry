// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): _getUsdxlATokenProxy
// stores usdxlATokenProxy, the proxy the pool uses, instead of the implementation.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and
// the run it performs.
import "../patch/src/test/55467-h-03-incorrect-proxy-address-tracking-misconfigures-usdxl-po.sol";

// Patch verification for finding 55467 (DeployUsdxlUtils tracks the aToken
// implementation as the proxy). The control (the same run mints on the
// implementation) is the PoC's own test,
// test/55467-h-03-incorrect-proxy-address-tracking-misconfigures-usdxl-po_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55467PatchTest is Test {
    /// Same run, patched getter: the exploit's check that the implementation was
    /// hit fails, so the whole run is rolled back and neither contract keeps 1000.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("did not hit the implementation"));
        e.run();

        assertEq(e.underlying().balanceOf(address(e.impl())), 0, "implementation holds 0");
        assertEq(e.underlying().balanceOf(address(e.proxy())), 0, "proxy holds 0 after revert");
        assertEq(e.impl().balanceOf(address(e)), 0, "implementation minted 0");
        assertEq(e.proxy().balanceOf(address(e)), 0, "proxy minted 0 after revert");
        assertEq(e.impl().treasury(), address(0), "implementation treasury unchanged");
        assertEq(e.proxy().treasury(), address(0), "proxy treasury unchanged after revert");
    }

    /// An honest supply through the patched getter still works: the 1000 lands on
    /// the proxy, and the implementation is left unused.
    function test_patched_supplyCreditsTheProxy() public {
        Underlying underlying = new Underlying();
        UsdxlAToken impl = new UsdxlAToken();
        UsdxlAToken proxy = new UsdxlAToken();
        DeployUsdxlUtils utils = new DeployUsdxlUtils(impl, proxy, underlying);

        underlying.mint(address(utils), 1000);
        address hit = utils._getUsdxlATokenProxy();
        utils.supply(address(this), 1000);

        assertEq(hit, address(proxy), "getter returns the proxy");
        assertEq(utils.trackedProxy(), address(proxy), "tracked proxy is the proxy");
        assertEq(underlying.balanceOf(address(proxy)), 1000, "proxy holds 1000");
        assertEq(underlying.balanceOf(address(impl)), 0, "implementation holds 0");
        assertEq(proxy.balanceOf(address(this)), 1000, "aToken minted on the proxy");
        assertEq(impl.balanceOf(address(this)), 0, "implementation minted 0");
        assertEq(proxy.treasury(), address(this), "treasury written on the proxy");
        assertEq(impl.treasury(), address(0), "implementation treasury unchanged");
        assertEq(underlying.balanceOf(address(utils)), 0, "utils spent the 1000");
    }
}
