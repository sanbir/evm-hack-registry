// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";

// Patch verification for the Arcadia RebalancerSpot exploit (Base, Jul 2025).
//
// The fix (patch/fix.diff): SwapLogic._swapViaRouter() reverts with InvalidRouter() when
// the router decoded from the initiator's swapData is an Arcadia Account
// (ArcadiaLogic.FACTORY.isAccount(router)). RebalancerSpot is an Asset Manager of its
// users' Accounts, so the arbitrary router.call must never be aimed at one.
// The patched runtime in patch/runtime/<address>.hex is the patched source (patch/src/...)
// compiled with the on-chain contract's exact compiler settings, immutables carried over;
// it is built by crypto-training's scripts/build-poc-patch.mjs and is the same code the
// EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2025-07-ArcadiaRebalancer_exp -vv

interface IERC20Like {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function transfer(address, uint256) external returns (bool);
    function transferFrom(address, address, uint256) external returns (bool);
    function allowance(address, address) external view returns (uint256);
}

interface IAttackerLike {
    function start(
        address victim,
        address rebalancer,
        address rebalancer2,
        address morphoOrHelper,
        address slipstreamNpm,
        address darcUsdc,
        address darcCbBtc,
        address darcWeth,
        address helper,
        address stakedSlipstreamAm,
        address weth,
        uint256 param
    ) external;
}

interface IRebalancerSpot {
    function rebalance(
        address account_,
        address positionManager,
        uint256 oldId,
        int24 tickLower,
        int24 tickUpper,
        bytes calldata swapData
    ) external;
    function setAccountInfo(address account_, address initiator, address hook) external;
    function setInitiatorInfo(uint256 tolerance, uint256 fee, uint256 minLiquidityRatio) external;
}

interface IArcadiaAccount {
    function owner() external view returns (address);
    function setAssetManager(address assetManager, bool value) external;
    function deposit(address[] calldata assets, uint256[] calldata ids, uint256[] calldata amounts) external;
}

interface ISlipstreamNpm {
    struct MintParams {
        address token0;
        address token1;
        int24 tickSpacing;
        int24 tickLower;
        int24 tickUpper;
        uint256 amount0Desired;
        uint256 amount1Desired;
        uint256 amount0Min;
        uint256 amount1Min;
        address recipient;
        uint256 deadline;
        uint160 sqrtPriceX96;
    }

    function mint(MintParams calldata params)
        external
        payable
        returns (uint256 tokenId, uint128 liquidity, uint256 amount0, uint256 amount1);
    function setApprovalForAll(address operator, bool approved) external;
    function ownerOf(uint256 tokenId) external view returns (address);
    function positions(uint256 tokenId)
        external
        view
        returns (
            uint96 nonce,
            address operator,
            address token0,
            address token1,
            int24 tickSpacing,
            int24 tickLower,
            int24 tickUpper,
            uint128 liquidity,
            uint256 feeGrowthInside0LastX128,
            uint256 feeGrowthInside1LastX128,
            uint128 tokensOwed0,
            uint128 tokensOwed1
        );
}

interface ICLPoolLike {
    function slot0()
        external
        view
        returns (uint160 sqrtPriceX96, int24 tick, uint16, uint16, uint16, bool);
}

/// An honest stand-in for a DEX router: pulls all approved tokenIn from the caller and pays
/// tokenOut at the pool's spot price plus 1%, from its own inventory.
contract HonestRouter {
    ICLPoolLike public immutable pool;

    constructor(ICLPoolLike pool_) {
        pool = pool_;
    }

    /// token0 -> token1 swap at the pool's spot price (+1%).
    function swap0to1(address token0, address token1) external returns (uint256 amountIn, uint256 amountOut) {
        amountIn = IERC20Like(token0).allowance(msg.sender, address(this));
        uint256 bal = IERC20Like(token0).balanceOf(msg.sender);
        if (bal < amountIn) amountIn = bal;
        require(IERC20Like(token0).transferFrom(msg.sender, address(this), amountIn), "pull");
        (uint160 sqrtPriceX96,,,,,) = pool.slot0();
        amountOut = (amountIn * sqrtPriceX96 / (1 << 96)) * sqrtPriceX96 / (1 << 96);
        amountOut = amountOut * 101 / 100;
        require(IERC20Like(token1).transfer(msg.sender, amountOut), "pay");
    }
}

address constant P_WETH = 0x4200000000000000000000000000000000000006;
address constant P_USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
address constant P_CBBTC = 0xcbB7C0000aB88B473b1f5aFd9ef808440eed33Bf;
address constant P_AERO = 0x940181a94A35A4569E4529A3CDfB74e38FD98631;
address constant P_USDS = 0x820C137fa70C8691f0e44Dc420a5e53c168921Dc;

address constant P_REBALANCER = 0xC729213B9b72694F202FeB9cf40FE8ba5F5A4509;
address constant P_VICTIM = 0x9529E5988ceD568898566782e88012cf11C3Ec99;
address constant P_DUMMY_ACCOUNT = 0xa6c64642B546026C768d3C20Ab9D2BCbbAD88712;
address constant P_ATTACKER_EOA = 0x0fa54E967a9CC5DF2af38BAbC376c91a29878615;
address constant P_ATTACK_CONTRACT = 0x6250DFD35ca9eee5Ea21b5837F6F21425BEe4553;
address constant P_ARG_B20A = 0xB20a0D866CC096C334FDF4A43cFc54a580735994;
address constant P_SLIPSTREAM_NPM = 0x827922686190790b37229fd06084350E74485b72;
address constant P_DARC_USDC = 0x3ec4a293Fb906DD2Cd440c20dECB250DeF141dF1;
address constant P_DARC_CBBTC = 0xa37E9b4369dc20940009030BfbC2088F09645e3B;
address constant P_DARC_WETH = 0x803ea69c7e87D1d6C86adeB40CB636cC0E6B98E2;
address constant P_ARG_CD01 = 0xCD01715b785B18863D549973133C5bfEfd91995D;
address constant P_STAKED_SS_AM = 0x1Dc7A0f5336F52724B650E39174cfcbbEdD67bF1;
// Slipstream USDC/cbBTC pool (tick spacing 100) used by the attack's dummy position.
address constant P_USDC_CBBTC_POOL = 0x4e962BB3889Bf030368F56810A9c96B83CB3E778;

contract ArcadiaRebalancerPatchTest is Test {
    uint256 constant BLOCK_TO_FORK = 32_881_498;
    string constant PATCHED_RUNTIME = "patch/runtime/0xc729213b9b72694f202feb9cf40fe8ba5f5a4509.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8548", BLOCK_TO_FORK);
        vm.label(P_REBALANCER, "RebalancerSpot");
        vm.label(P_VICTIM, "VictimAccount");
        vm.label(P_DUMMY_ACCOUNT, "DummyAccount");
        vm.label(P_ATTACK_CONTRACT, "AttackContract");
    }

    function _applyPatch() internal {
        vm.etch(P_REBALANCER, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The live attack call from test/ArcadiaRebalancer_exp.sol.
    function _attack() internal {
        vm.prank(P_ATTACKER_EOA, P_ATTACKER_EOA);
        IAttackerLike(P_ATTACK_CONTRACT).start(
            P_VICTIM,
            P_REBALANCER,
            P_REBALANCER,
            P_ARG_B20A,
            P_SLIPSTREAM_NPM,
            P_DARC_USDC,
            P_DARC_CBBTC,
            P_DARC_WETH,
            P_ARG_CD01,
            P_STAKED_SS_AM,
            P_WETH,
            150 ether
        );
    }

    /// Control: on the original code the victim Account is emptied and the attack contract keeps ~197.7 WETH.
    function test_vulnerable_victimAccountDrained() public {
        uint256 usdcBefore = IERC20Like(P_USDC).balanceOf(P_VICTIM);
        uint256 lootBefore = IERC20Like(P_WETH).balanceOf(P_ATTACK_CONTRACT);
        _attack();
        emit log_named_decimal_uint("vulnerable: victim USDC before", usdcBefore, 6);
        emit log_named_decimal_uint("vulnerable: victim USDC after", IERC20Like(P_USDC).balanceOf(P_VICTIM), 6);
        uint256 loot = IERC20Like(P_WETH).balanceOf(P_ATTACK_CONTRACT) - lootBefore;
        emit log_named_decimal_uint("vulnerable: attack contract WETH gained", loot, 18);
        assertEq(IERC20Like(P_USDC).balanceOf(P_VICTIM), 0, "victim USDC drained");
        assertEq(IERC20Like(P_AERO).balanceOf(P_VICTIM), 0, "victim AERO drained");
        assertEq(IERC20Like(P_USDS).balanceOf(P_VICTIM), 0, "victim USDS drained");
        assertGt(loot, 100 ether, "attacker profit");
    }

    /// Same attack, patched RebalancerSpot: the victim Account is refused as a router, the whole
    /// transaction reverts, and the victim keeps everything.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 usdcBefore = IERC20Like(P_USDC).balanceOf(P_VICTIM);
        uint256 aeroBefore = IERC20Like(P_AERO).balanceOf(P_VICTIM);
        uint256 usdsBefore = IERC20Like(P_USDS).balanceOf(P_VICTIM);
        uint256 lootBefore = IERC20Like(P_WETH).balanceOf(P_ATTACK_CONTRACT);

        vm.expectRevert(abi.encodeWithSignature("InvalidRouter()"));
        _attack();

        emit log_named_decimal_uint("patched: victim USDC", IERC20Like(P_USDC).balanceOf(P_VICTIM), 6);
        emit log_named_decimal_uint("patched: victim AERO", IERC20Like(P_AERO).balanceOf(P_VICTIM), 18);
        emit log_named_decimal_uint("patched: victim USDS", IERC20Like(P_USDS).balanceOf(P_VICTIM), 18);
        assertGt(usdcBefore, 0, "setup: victim holds USDC");
        assertEq(IERC20Like(P_USDC).balanceOf(P_VICTIM), usdcBefore, "victim USDC intact");
        assertEq(IERC20Like(P_AERO).balanceOf(P_VICTIM), aeroBefore, "victim AERO intact");
        assertEq(IERC20Like(P_USDS).balanceOf(P_VICTIM), usdsBefore, "victim USDS intact");
        assertEq(IERC20Like(P_WETH).balanceOf(P_ATTACK_CONTRACT), lootBefore, "no WETH for the attacker");
    }

    /// Account owner: allow RebalancerSpot, pick an initiator, put a USDC/cbBTC position in the Account.
    function _depositPosition(address initiator) internal returns (uint256 oldId) {
        address owner = IArcadiaAccount(P_DUMMY_ACCOUNT).owner();
        vm.prank(initiator);
        IRebalancerSpot(P_REBALANCER).setInitiatorInfo(9_999_999_999_999_999, 0, 0.98e18);
        deal(P_USDC, owner, 1_773_463_824);
        deal(P_CBBTC, owner, 2_832_455);
        vm.startPrank(owner);
        IArcadiaAccount(P_DUMMY_ACCOUNT).setAssetManager(P_REBALANCER, true);
        IRebalancerSpot(P_REBALANCER).setAccountInfo(P_DUMMY_ACCOUNT, initiator, address(0));
        IERC20Like(P_USDC).approve(P_SLIPSTREAM_NPM, type(uint256).max);
        IERC20Like(P_CBBTC).approve(P_SLIPSTREAM_NPM, type(uint256).max);
        (oldId,,,) = ISlipstreamNpm(P_SLIPSTREAM_NPM).mint(
            ISlipstreamNpm.MintParams({
                token0: P_USDC,
                token1: P_CBBTC,
                tickSpacing: 100,
                tickLower: -71_100,
                tickUpper: -70_100,
                amount0Desired: 1_773_463_824,
                amount1Desired: 2_832_455,
                amount0Min: 0,
                amount1Min: 0,
                recipient: owner,
                deadline: block.timestamp,
                sqrtPriceX96: 0
            })
        );
        ISlipstreamNpm(P_SLIPSTREAM_NPM).setApprovalForAll(P_DUMMY_ACCOUNT, true);
        address[] memory assets = new address[](1);
        uint256[] memory ids = new uint256[](1);
        uint256[] memory amounts = new uint256[](1);
        assets[0] = P_SLIPSTREAM_NPM;
        ids[0] = oldId;
        amounts[0] = 1;
        IArcadiaAccount(P_DUMMY_ACCOUNT).deposit(assets, ids, amounts);
        vm.stopPrank();
        assertEq(ISlipstreamNpm(P_SLIPSTREAM_NPM).ownerOf(oldId), P_DUMMY_ACCOUNT, "position in the Account");
    }

    function _newIdFromLogs() internal returns (uint256 newId) {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bytes32 rebalanceTopic = keccak256("Rebalance(address,address,uint256,uint256)");
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == P_REBALANCER && logs[i].topics[0] == rebalanceTopic) {
                (, newId) = abi.decode(logs[i].data, (uint256, uint256));
            }
        }
    }

    /// The patched RebalancerSpot still rebalances: an honest initiator rebalances a position held
    /// in an Account through a (non-Account) router via the patched _swapViaRouter().
    function test_patched_rebalanceViaRouterStillWorks() public {
        _applyPatch();
        address initiator = makeAddr("initiator");
        HonestRouter router = new HonestRouter(ICLPoolLike(P_USDC_CBBTC_POOL));
        deal(P_CBBTC, address(router), 10e8);
        uint256 oldId = _depositPosition(initiator);

        // Initiator: move the position to a new range; the USDC -> cbBTC swap goes through the router.
        bytes memory swapData = abi.encode(
            address(router), uint256(1e12), abi.encodeCall(HonestRouter.swap0to1, (P_USDC, P_CBBTC))
        );
        vm.recordLogs();
        vm.prank(initiator);
        IRebalancerSpot(P_REBALANCER).rebalance(P_DUMMY_ACCOUNT, P_SLIPSTREAM_NPM, oldId, -81_100, -80_100, swapData);
        uint256 newId = _newIdFromLogs();

        assertGt(newId, oldId, "new position minted");
        assertEq(ISlipstreamNpm(P_SLIPSTREAM_NPM).ownerOf(newId), P_DUMMY_ACCOUNT, "new position back in the Account");
        (,,,,, int24 tickLower, int24 tickUpper, uint128 newLiquidity,,,,) =
            ISlipstreamNpm(P_SLIPSTREAM_NPM).positions(newId);
        assertEq(tickLower, -81_100, "new lower tick");
        assertEq(tickUpper, -80_100, "new upper tick");
        assertGt(newLiquidity, 0, "liquidity added");
        uint256 usdcSwapped = IERC20Like(P_USDC).balanceOf(address(router));
        uint256 cbBtcPaid = 10e8 - IERC20Like(P_CBBTC).balanceOf(address(router));
        assertGt(usdcSwapped, 0, "router received USDC");
        assertGt(cbBtcPaid, 0, "router paid cbBTC");
        assertEq(IERC20Like(P_USDC).balanceOf(P_REBALANCER), 0, "no USDC left on RebalancerSpot");
        assertEq(IERC20Like(P_CBBTC).balanceOf(P_REBALANCER), 0, "no cbBTC left on RebalancerSpot");
        emit log_named_uint("patched: new position id", newId);
        emit log_named_uint("patched: new position liquidity", newLiquidity);
        emit log_named_decimal_uint("patched: USDC swapped via router", usdcSwapped, 6);
        emit log_named_decimal_uint("patched: cbBTC paid by router", cbBtcPaid, 8);
    }
}
