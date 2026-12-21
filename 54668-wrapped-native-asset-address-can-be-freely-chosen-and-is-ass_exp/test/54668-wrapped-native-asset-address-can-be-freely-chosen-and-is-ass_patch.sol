// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): wrapAndCreateWithDurations
// calls _safeWrap, which reverts unless deposit credits exactly msg.value tokens.
// That is the check Sablier shipped in v2-periphery commit 3bbb0f13. The header
// states that check. The Exploit and the attack it runs are unchanged.
import {
    Exploit,
    Lockup,
    ProxyTarget,
    RealWETH,
    UserProxy
} from "../patch/src/test/54668-wrapped-native-asset-address-can-be-freely-chosen-and-is-ass.sol";

// Patch verification for finding 54668 (caller-chosen wrapped native).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/54668-wrapped-native-asset-address-can-be-freely-chosen-and-is-ass_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding54668PatchTest is Test {
    receive() external payable {}

    /// Same attack, patched ProxyTarget: the wrap credits 0, so the call reverts
    /// and the caller never receives the proxy's tokens.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.deal(address(this), 9 ether);

        vm.expectRevert(
            abi.encodeWithSelector(ProxyTarget.SablierV2ProxyTarget_CreditAmountMismatch.selector, uint256(8 ether), uint256(0))
        );
        e.run{value: 8 ether}();

        assertEq(e.token().balanceOf(address(this)), 0, "caller received nothing");
        assertEq(e.token().balanceOf(address(e.proxy())), 0, "funding rolled back with the revert");
        assertEq(e.lockup().streams(), 0, "no stream created");
    }

    /// The patched target still wraps real WETH 1:1 and leaves a pre-existing
    /// WETH balance in the proxy.
    function test_patched_realWethWrapKeepsExistingBalance() public {
        RealWETH weth = new RealWETH();
        Lockup lockup = new Lockup();
        ProxyTarget target = new ProxyTarget();
        UserProxy proxy = new UserProxy(address(this));

        weth.mint(address(proxy), 8 ether);
        vm.deal(address(this), 8 ether);

        ProxyTarget.CreateWithDurations memory params =
            ProxyTarget.CreateWithDurations({recipient: address(this), totalAmount: 0, asset: address(weth)});
        proxy.execute{value: 8 ether}(
            address(target), abi.encodeCall(ProxyTarget.wrapAndCreateWithDurations, (address(lockup), params))
        );

        assertEq(weth.balanceOf(address(proxy)), 8 ether, "pre-existing WETH stays");
        assertEq(weth.balanceOf(address(this)), 8 ether, "caller receives only the ETH just wrapped");
        assertEq(lockup.streams(), 1, "stream created");
    }
}
