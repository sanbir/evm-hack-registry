// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.19;

import "forge-std/Test.sol";

// Patched copy of the flattened PoC (patch/fix.diff). sendForLeverage reverts for a
// native underlying, and leverageDownInternal returns the credited TOFT instead of
// calling IERC20(address(0)).approve. The Exploit and its attack are unchanged.
import "../patch/src/test/27536-h-46-toft-leveragedown-always-fails-if-toft-is-a-wrapper-for.sol";

// Patch verification for finding 27536 (H-46). The control — native leverageDown parks
// a failed message, the ERC20 control completes — is the PoC's own test,
// test/27536-h-46-toft-leveragedown-always-fails-if-toft-is-a-wrapper-for_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract H46_TOFT_LeverageDown_Native_Patch is Test {
    uint16 internal constant HOST_CHAIN = 1;
    uint16 internal constant SRC_CHAIN = 2;
    uint64 internal constant NONCE = 1;
    uint256 internal constant AMOUNT = 1e18;
    address internal constant REMOTE = address(0xBEEF);

    function _payload(Exploit exp, address leverageFor) internal view returns (bytes memory) {
        IUSDOBase.ILeverageSwapData memory swapData =
            IUSDOBase.ILeverageSwapData({tokenOut: address(exp.usdo()), amountOutMin: 0, data: ""});
        IUSDOBase.ILeverageExternalContractsData memory externalData = IUSDOBase.ILeverageExternalContractsData({
            swapper: address(exp.swapper()),
            magnetar: address(exp.magnetar()),
            tOft: address(0),
            srcMarket: address(0xDEAD)
        });
        IUSDOBase.ILeverageLZData memory lzData = IUSDOBase.ILeverageLZData({
            srcExtraGasLimit: 200_000,
            lzSrcChainId: SRC_CHAIN,
            lzDstChainId: HOST_CHAIN,
            zroPaymentAddress: address(0),
            dstAirdropAdapterParam: "",
            srcAirdropAdapterParam: "",
            refundAddress: address(this)
        });
        return abi.encode(
            uint16(776), // PT_LEVERAGE_MARKET_DOWN
            bytes32(uint256(uint160(REMOTE))),
            AMOUNT,
            swapData,
            externalData,
            lzData,
            leverageFor
        );
    }

    function _path(address toft) internal pure returns (bytes memory) {
        return abi.encodePacked(REMOTE, toft);
    }

    /// Same attack as Exploit.run(): fund the native TOFT and deliver PT_LEVERAGE_MARKET_DOWN.
    /// The patched module does not park the packet, so the PoC's own require reverts.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        vm.deal(address(this), 3 ether);

        vm.expectRevert(bytes("native leverageDown should be parked FAILED"));
        exp.run{value: AMOUNT}();

        // The revert rolls the delivery back. Nothing is left parked, and the swapper
        // was not asked to pull address(0).
        TapiocaOFT nativeToft = exp.nativeToft();
        assertEq(nativeToft.failedMessages(SRC_CHAIN, _path(address(nativeToft)), NONCE), bytes32(0));
        assertEq(nativeToft.balanceOf(address(exp)), 0, "no credited TOFT survives the revert");
        assertFalse(exp.swapper().swapReached(), "swapper must not be left marked");
        assertEq(address(exp).balance, 0, "seed native is not kept");
    }

    /// An inbound native leverage-down packet completes: the user receives the credited
    /// TOFT, the message is not stored, and the ERC20 approve is never reached.
    function test_patched_nativeInboundReturnsCreditedToft() public {
        Exploit exp = new Exploit();
        TapiocaOFT nativeToft = exp.nativeToft();
        bytes memory path = _path(address(nativeToft));
        uint256 supplyBefore = nativeToft.totalSupply();

        exp.endpoint().deliver(address(nativeToft), SRC_CHAIN, path, NONCE, _payload(exp, address(this)));

        assertEq(nativeToft.failedMessages(SRC_CHAIN, path, NONCE), bytes32(0), "packet must not be parked");
        assertEq(nativeToft.balanceOf(address(this)), AMOUNT, "user receives the credited TOFT");
        assertEq(nativeToft.balanceOf(address(nativeToft)), 0, "TOFT does not keep the credit");
        assertEq(nativeToft.totalSupply(), supplyBefore + AMOUNT, "credit is minted once");
        assertEq(address(nativeToft).balance, 0, "native underlying is not unwrapped");
        assertFalse(exp.swapper().swapReached(), "swapper is not called for native");
        assertFalse(exp.usdo().repayReached(), "repay is not called for native");
    }

    /// The ERC20 leverage-down leg is unchanged: it still clears approve, swap, and repay.
    function test_patched_erc20LeverageDownStillCompletes() public {
        Exploit exp = new Exploit();
        TapiocaOFT erc20Toft = exp.erc20Toft();
        bytes memory path = _path(address(erc20Toft));

        exp.endpoint().deliver(address(erc20Toft), SRC_CHAIN, path, NONCE, _payload(exp, address(this)));

        assertEq(erc20Toft.failedMessages(SRC_CHAIN, path, NONCE), bytes32(0), "ERC20 packet must succeed");
        assertTrue(exp.swapper().swapReached(), "ERC20 path still reaches the swapper");
        assertTrue(exp.usdo().repayReached(), "ERC20 path still reaches repay");
    }

    /// Sponsor's send-side guard: a native TOFT cannot start leverage-down, so nothing is burned.
    function test_patched_sendForLeverageRejectsNative() public {
        Exploit exp = new Exploit();
        TapiocaOFT nativeToft = exp.nativeToft();
        uint256 supplyBefore = nativeToft.totalSupply();

        IUSDOBase.ILeverageSwapData memory swapData =
            IUSDOBase.ILeverageSwapData({tokenOut: address(exp.usdo()), amountOutMin: 0, data: ""});
        IUSDOBase.ILeverageExternalContractsData memory externalData = IUSDOBase.ILeverageExternalContractsData({
            swapper: address(exp.swapper()),
            magnetar: address(exp.magnetar()),
            tOft: address(0),
            srcMarket: address(0xDEAD)
        });
        IUSDOBase.ILeverageLZData memory lzData = IUSDOBase.ILeverageLZData({
            srcExtraGasLimit: 200_000,
            lzSrcChainId: SRC_CHAIN,
            lzDstChainId: HOST_CHAIN,
            zroPaymentAddress: address(0),
            dstAirdropAdapterParam: "",
            srcAirdropAdapterParam: "",
            refundAddress: address(this)
        });

        vm.expectRevert(bytes("TOFT_native"));
        nativeToft.sendForLeverage(AMOUNT, address(this), lzData, swapData, externalData);

        assertEq(nativeToft.totalSupply(), supplyBefore, "rejected send burns nothing");
        assertEq(nativeToft.balanceOf(address(this)), 0, "caller keeps no surprise balance");
    }
}
