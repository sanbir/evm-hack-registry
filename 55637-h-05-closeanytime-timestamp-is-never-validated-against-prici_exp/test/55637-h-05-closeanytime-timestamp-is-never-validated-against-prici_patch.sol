// SPDX-License-Identifier: MIT
pragma solidity 0.8.4;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BufferRouter.closeAnytime
// skips a close unless the user's close timestamp equals the publisher pricing
// timestamp, the check 0x52 recommended for H-05. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/55637-h-05-closeanytime-timestamp-is-never-validated-against-prici.sol";

// Patch verification for finding 55637 (closeAnytime never ties the user's close
// timestamp to the pricing timestamp). The control (the mismatched close settles
// the winning option worthless on the original code) is the PoC's own test,
// test/55637-h-05-closeanytime-timestamp-is-never-validated-against-prici_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55637PatchTest is Test {
    address internal constant VICTIM = address(0xA11CE);
    address internal constant OTHER = address(0xBEEF);
    address internal constant SF_SINK = address(0x5E77);

    uint256 internal constant STRIKE = 1_000e8;
    uint256 internal constant AMOUNT = 100e6;
    uint256 internal constant FEE = 60e6;
    uint256 internal constant T_USER = 5_000;

    MockUSDC_S internal usdc;
    BufferBinaryPool internal pool;
    BufferBinaryOptions internal options;
    OptionsConfig internal config;
    Registrar_S internal registrar;
    RouterView internal router;
    Wallet1271_S internal oneCT;
    Wallet1271_S internal publisher;
    LpHelper_S internal lp;

    function _deployStack() internal {
        usdc = new MockUSDC_S();
        pool = new BufferBinaryPool(ERC20(address(usdc)), 0);
        config = new OptionsConfig(pool);
        options = new BufferBinaryOptions();
        registrar = new Registrar_S();
        oneCT = new Wallet1271_S();
        publisher = new Wallet1271_S();
        lp = new LpHelper_S();
        router = new RouterView(address(publisher), address(publisher), address(this), address(registrar));

        options.initialize(
            ERC20(address(usdc)),
            ILiquidityPool(address(pool)),
            IOptionsConfig(address(config)),
            IReferralStorage(address(new Referral_S())),
            IBufferBinaryOptions.AssetCategory.Crypto,
            "ETH",
            "USD"
        );
        config.setIV(10_000);
        config.setSettlementFeeDisbursalContract(SF_SINK);
        config.setOptionStorageContract(address(new OptionStorage_S()));
        config.setPoolOIStorageContract(address(new PoolOIStorage_S()));
        config.setBoosterContract(address(new Booster_S()));
        config.setEarlyCloseThreshold(0);
        config.toggleEarlyClose();

        pool.grantRole(pool.OPTION_ISSUER_ROLE(), address(options));
        options.grantRole(options.ROUTER_ROLE(), address(router));
        options.approvePoolToTransferTokenX();
        router.setInPrivateKeeperMode();

        usdc.mint(address(lp), 1_000e6);
        lp.provide(pool, usdc, 1_000e6);
    }

    function _params(
        uint256 optId,
        uint256 price,
        bool isAbove,
        uint256 mdTs,
        uint256 pubTs,
        uint256 userTs
    ) internal view returns (IBufferRouter.CloseAnytimeParams memory cap) {
        IBufferRouter.CloseTradeParams memory ctp = IBufferRouter.CloseTradeParams({
            optionId: optId,
            targetContract: address(options),
            closingPrice: price,
            isAbove: isAbove,
            marketDirectionSignInfo: IBufferRouter.SignInfo({signature: hex"01", timestamp: mdTs}),
            publisherSignInfo: IBufferRouter.SignInfo({signature: hex"01", timestamp: pubTs})
        });
        cap = IBufferRouter.CloseAnytimeParams({
            closeTradeParams: ctp,
            userSignInfo: IBufferRouter.SignInfo({signature: hex"01", timestamp: userTs})
        });
    }

    function _attest(IBufferRouter.CloseAnytimeParams memory cap, uint256 queueId) internal {
        oneCT.approve(router.closeAnytimeDigest("ETHUSD", cap.userSignInfo.timestamp, cap.closeTradeParams.optionId));
        oneCT.approve(router.marketDirectionDigest(cap.closeTradeParams, queueId));
        publisher.approve(
            router.publisherDigest(
                "ETHUSD",
                cap.closeTradeParams.publisherSignInfo.timestamp,
                cap.closeTradeParams.closingPrice
            )
        );
    }

    function _close(IBufferRouter.CloseAnytimeParams memory cap) internal {
        IBufferRouter.CloseAnytimeParams[] memory arr = new IBufferRouter.CloseAnytimeParams[](1);
        arr[0] = cap;
        router.closeAnytime(arr);
    }

    function _state(uint256 optId) internal view returns (uint256 s) {
        (IBufferBinaryOptions.State st, , , , , , , ) = options.options(optId);
        s = uint256(st);
    }

    function _seed(address user, uint256 queueId) internal returns (uint256 optionId) {
        registrar.setOneCT(user, address(oneCT));
        usdc.mint(address(options), FEE);
        optionId = router.seedOption(
            address(options),
            user,
            address(oneCT),
            queueId,
            STRIKE,
            AMOUNT,
            FEE,
            1_000,
            3_600
        );
    }

    /// Same attack, patched router: the mismatched close is skipped, run() reverts
    /// on its harm check, and a replay of that close leaves the option Active.
    function test_patched_exploitBlocked() public {
        vm.warp(50_000);
        Exploit exploit = new Exploit();
        vm.expectRevert(bytes("victim option not worthless"));
        exploit.run();

        _deployStack();
        uint256 optId = _seed(VICTIM, 1);
        IBufferRouter.CloseAnytimeParams memory intercepted =
            _params(optId, 900e8, true, T_USER, 9_000, T_USER);
        _attest(intercepted, 1);

        uint256 vicBefore = usdc.balanceOf(VICTIM);
        uint256 poolBefore = usdc.balanceOf(address(pool));
        _close(intercepted);

        assertEq(_state(optId), uint256(IBufferBinaryOptions.State.Active), "victim option still Active");
        assertEq(usdc.balanceOf(VICTIM) - vicBefore, 0, "victim received nothing from the mismatched close");
        assertEq(usdc.balanceOf(address(pool)), poolBefore, "pool USDC unchanged");
        emit log_named_uint("patched victim payout after mismatched close (USDC 1e6)", usdc.balanceOf(VICTIM) - vicBefore);
        emit log_named_uint("patched victim option state (1=Active)", _state(optId));
    }

    /// Honest close: matching user and publisher timestamps at the ITM price still
    /// pays the full 100 USDC, and a later matching OTM close still expires worthless.
    function test_patched_matchingTimestampCloseStillPays() public {
        vm.warp(50_000);
        _deployStack();

        uint256 winId = _seed(OTHER, 2);
        IBufferRouter.CloseAnytimeParams memory intended =
            _params(winId, 1_500e8, true, T_USER, T_USER, T_USER);
        _attest(intended, 2);
        uint256 otherBefore = usdc.balanceOf(OTHER);
        _close(intended);
        uint256 paid = usdc.balanceOf(OTHER) - otherBefore;
        assertEq(paid, AMOUNT, "matching-timestamp ITM close pays the full 100");
        assertEq(_state(winId), uint256(IBufferBinaryOptions.State.Exercised), "winning option exercised");

        uint256 loseId = _seed(VICTIM, 1);
        IBufferRouter.CloseAnytimeParams memory otm =
            _params(loseId, 900e8, true, T_USER, T_USER, T_USER);
        _attest(otm, 1);
        uint256 vicBefore = usdc.balanceOf(VICTIM);
        _close(otm);
        assertEq(usdc.balanceOf(VICTIM) - vicBefore, 0, "matching-timestamp OTM close pays 0");
        assertEq(_state(loseId), uint256(IBufferBinaryOptions.State.Expired), "OTM option expired");

        emit log_named_uint("honest matching-timestamp payout (USDC 1e6)", paid);
    }
}
