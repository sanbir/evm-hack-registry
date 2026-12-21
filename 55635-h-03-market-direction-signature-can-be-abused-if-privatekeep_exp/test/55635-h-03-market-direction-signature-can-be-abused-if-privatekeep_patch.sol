// SPDX-License-Identifier: MIT
pragma solidity 0.8.4;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BufferRouter
// `_validateKeeper` always requires `isKeeper[msg.sender]`, the keeper check
// Buffer shipped in PR #4 (commit 80ebd95). Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/55635-h-03-market-direction-signature-can-be-abused-if-privatekeep.sol";

// Patch verification for finding 55635 (market direction chosen at close).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/55635-h-03-market-direction-signature-can-be-abused-if-privatekeep_exp.sol.
//
// Run offline: forge test --offline -vv
contract PoC_55635_PatchTest is Test {
    uint256 internal constant STRIKE = 1_000e8;
    uint256 internal constant AMOUNT = 100e6;
    uint256 internal constant FEE = 60e6;
    uint256 internal constant LP_LIQUIDITY = 1_000e6;

    /// Same attack, patched router: closeAnytime reverts because the caller is
    /// not a keeper, so the post-hoc winning put never pays out.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MockUSDC_S usdc = exploit.usdc();
        BufferBinaryPool pool = exploit.pool();

        vm.warp(50_000);
        vm.expectRevert(bytes("Keeper: forbidden"));
        exploit.run();

        assertEq(usdc.balanceOf(address(exploit)), 0, "attacker received no payout");
        assertEq(usdc.balanceOf(address(pool)), LP_LIQUIDITY, "LP pool intact");
        assertFalse(exploit.proven(), "harm flag stays false");
        emit log_named_uint("attacker USDC after patched run (1e6)", usdc.balanceOf(address(exploit)));
        emit log_named_uint("pool USDC after patched run (1e6)", usdc.balanceOf(address(pool)));
    }

    /// A registered keeper can still close an honest option. A committed call
    /// with the price below strike expires worthless and pays 0.
    function test_patched_keeperClosesHonestCall() public {
        Exploit exploit = new Exploit();
        RouterView router = exploit.router();
        vm.warp(50_000);
        vm.prank(address(exploit));
        router.setKeeper(address(this), true);

        uint256 optId = _seedHonestCall(exploit);
        _keeperCloseHonestCall(exploit, optId);

        (IBufferBinaryOptions.State st, , , , , , , ) = exploit.options().options(optId);
        assertEq(uint256(st), uint256(IBufferBinaryOptions.State.Expired), "honest call expired");
        assertEq(exploit.usdc().balanceOf(address(0xBEEF)), 0, "honest call paid 0");
        emit log_named_uint("honest keeper-close payout (USDC 1e6)", exploit.usdc().balanceOf(address(0xBEEF)));
    }

    function _seedHonestCall(Exploit exploit) internal returns (uint256 optId) {
        exploit.registrar().setOneCT(address(0xBEEF), address(exploit.oneCT()));
        exploit.usdc().mint(address(exploit.options()), FEE);
        optId = exploit.router().seedOption(
            address(exploit.options()),
            address(0xBEEF),
            address(exploit.oneCT()),
            2,
            STRIKE,
            AMOUNT,
            FEE,
            1_000,
            3_600
        );
    }

    function _keeperCloseHonestCall(Exploit exploit, uint256 optId) internal {
        uint256 closingTime = 5_000;
        uint256 closingPrice = 900e8;
        IBufferRouter.CloseTradeParams memory ctp = IBufferRouter.CloseTradeParams({
            optionId: optId,
            targetContract: address(exploit.options()),
            closingPrice: closingPrice,
            isAbove: true,
            marketDirectionSignInfo: IBufferRouter.SignInfo({signature: hex"01", timestamp: closingTime}),
            publisherSignInfo: IBufferRouter.SignInfo({signature: hex"01", timestamp: closingTime})
        });
        IBufferRouter.CloseAnytimeParams memory cap = IBufferRouter.CloseAnytimeParams({
            closeTradeParams: ctp,
            userSignInfo: IBufferRouter.SignInfo({signature: hex"01", timestamp: closingTime})
        });
        exploit.oneCT().approve(exploit.router().closeAnytimeDigest("ETHUSD", closingTime, optId));
        exploit.oneCT().approve(exploit.router().marketDirectionDigest(ctp, 2));
        exploit.publisher().approve(exploit.router().publisherDigest("ETHUSD", closingTime, closingPrice));
        IBufferRouter.CloseAnytimeParams[] memory arr = new IBufferRouter.CloseAnytimeParams[](1);
        arr[0] = cap;
        exploit.router().closeAnytime(arr);
    }
}
