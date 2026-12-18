// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.23;

import "forge-std/Test.sol";
import {SizeCredit as SizeCreditExploit} from "./2025-08-SizeCredit.sol";

// Patch verification for the Size Credit LeverageUp arbitrary call (Aug 2025).
//
// The fix (patch/fix.diff): DexSwap._swapGenericRoute() reverts with
// Errors.INVALID_ADDRESS(router) unless the decoded router is one of the router
// immutables the zap was deployed with (oneInchAggregator, unoswapRouter,
// uniswapV2Router, uniswapV3Router). The caller can no longer point the low-level call
// at a token and spend the allowances users gave the zap.
// The patched runtime in patch/runtime/<address>.hex is the patched source compiled with
// the on-chain contract's exact compiler settings, immutables carried over; it is built
// by crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM
// Playground runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2025-08-SizeCredit_exp --match-path test/SizeCredit_patch.sol -vv

interface IERC20Like {
    function balanceOf(address) external view returns (uint256);
    function allowance(address, address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

// ---------------------------------------------------------------------------------
// Honest-flow mocks for the functionality test (the offline fork state only holds the
// contracts the exploit touched, so there is no real Size market or DEX router in it).
// ---------------------------------------------------------------------------------

contract MockERC20 {
    string public name;
    uint8 public constant decimals = 18;
    address public immutable minter;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    constructor(string memory n, address m) {
        name = n;
        minter = m;
    }

    function mint(address to, uint256 amount) external {
        require(msg.sender == minter, "minter");
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (allowance[from][msg.sender] != type(uint256).max) allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

/// A 1:1 swap router; placed (vm.etch) at the zap's configured uniswapV3Router address.
contract MockRouter {
    function swapExactIn(address tokenIn, address tokenOut, uint256 amountIn, address to) external {
        MockERC20(tokenIn).transferFrom(msg.sender, address(this), amountIn);
        MockERC20(tokenOut).transfer(to, amountIn);
    }
}

struct DepositParamsM {
    address token;
    uint256 amount;
    address to;
}

/// A minimal honest Size market: deposit() pulls the collateral from the zap and credits
/// the user's collateral balance (a receipt token minted by the market).
contract MockSize {
    MockERC20 public immutable underlyingCollateral; // e.g. a PT
    MockERC20 public immutable underlyingBorrow; // e.g. USDC
    MockERC20 public immutable collateralToken; // deposit receipt
    MockERC20 public immutable debtToken; // stays 0 in this flow

    constructor(MockERC20 coll, MockERC20 borrow) {
        underlyingCollateral = coll;
        underlyingBorrow = borrow;
        collateralToken = new MockERC20("szPT", address(this));
        debtToken = new MockERC20("szDebt", address(this));
    }

    function riskConfig() external pure returns (uint256, uint256, uint256, uint256, uint256, uint256) {
        // crOpening 150%, crLiquidation 130%, minimumCreditBorrowAToken, borrowATokenCap, minTenor, maxTenor
        return (1.5e18, 1.3e18, 10e18, 1_000_000e18, 1 hours, 365 days);
    }

    function data() external view returns (uint256, uint256, address, address, address, address, address, address) {
        return (
            0,
            0,
            address(underlyingCollateral),
            address(underlyingBorrow),
            address(collateralToken),
            address(0), // borrowAToken: not read when the target leverage is already met
            address(debtToken),
            address(0) // variablePool
        );
    }

    function oracle() external view returns (address, uint64) {
        return (address(this), 0);
    }

    function getPrice() external pure returns (uint256) {
        return 1e18;
    }

    function deposit(DepositParamsM memory p) external {
        underlyingCollateral.transferFrom(msg.sender, address(this), p.amount);
        collateralToken.mint(p.to, p.amount);
    }

    function debtTokenAmountToCollateralTokenAmount(uint256 x) external pure returns (uint256) {
        return x;
    }
}

struct SellCreditMarketParamsM {
    address lender;
    uint256 creditPositionId;
    uint256 amount;
    uint256 tenor;
    uint256 deadline;
    uint256 maxAPR;
    bool exactAmountIn;
}

struct SwapParamsM {
    uint8 method; // SwapMethod: 4 = GenericRoute
    bytes data;
}

struct GenericRouteParamsM {
    address router;
    address tokenIn;
    bytes data;
}

interface ILeverageUpM {
    function leverageUpWithSwap(
        address size,
        SellCreditMarketParamsM[] memory sellCreditMarketParamsArray,
        address tokenIn,
        uint256 amount,
        uint256 leveragePercent,
        uint256 borrowPercent,
        SwapParamsM[] memory swapParamsArray
    ) external;
    function uniswapV3Router() external view returns (address);
}

contract SizeCreditPatchTest is Test {
    address constant LEVERAGE_UP = 0xF4a21Ac7e51d17A0e1C8B59f7a98bb7A97806f14;
    IERC20Like constant PT = IERC20Like(0x23E60d1488525bf4685f53b3aa8E676c30321066);
    address constant VICTIM = 0x83eCCb05386B2d10D05e1BaEa8aC89b5B7EA8290;
    string constant PATCHED_RUNTIME = "patch/runtime/0xf4a21ac7e51d17a0e1c8b59f7a98bb7a97806f14.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 23145764 - 1);
        vm.label(LEVERAGE_UP, "LeverageUp");
        vm.label(address(PT), "PT-wstUSR-25SEP2025");
        vm.label(VICTIM, "Victim");
    }

    function _applyPatch() internal {
        vm.etch(LEVERAGE_UP, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: on the original code the GenericRoute call spends the victim's allowance.
    function test_vulnerable_exploitDrainsApproval() public {
        uint256 victimBefore = PT.balanceOf(VICTIM);
        SizeCreditExploit exploit = new SizeCreditExploit();
        exploit.testExploit();
        emit log_named_decimal_uint("vulnerable: attacker PT", PT.balanceOf(address(exploit)), 18);
        emit log_named_decimal_uint("vulnerable: victim PT lost", victimBefore - PT.balanceOf(VICTIM), 18);
        assertEq(PT.balanceOf(address(exploit)), 20_000e18, "attacker takes the full allowance");
        assertEq(victimBefore - PT.balanceOf(VICTIM), 20_000e18, "victim loses 20,000 PT");
        assertEq(PT.allowance(VICTIM, LEVERAGE_UP), 0, "allowance consumed");
    }

    /// Patched: the same attack reverts at the router check; nothing moves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 victimBefore = PT.balanceOf(VICTIM);
        uint256 allowanceBefore = PT.allowance(VICTIM, LEVERAGE_UP);
        SizeCreditExploit exploit = new SizeCreditExploit();

        vm.expectRevert(abi.encodeWithSignature("INVALID_ADDRESS(address)", address(PT)));
        exploit.testExploit();

        emit log_named_decimal_uint("patched: attacker PT", PT.balanceOf(address(exploit)), 18);
        emit log_named_decimal_uint("patched: victim PT", PT.balanceOf(VICTIM), 18);
        emit log_named_decimal_uint("patched: victim allowance to LeverageUp", PT.allowance(VICTIM, LEVERAGE_UP), 18);
        assertEq(PT.balanceOf(address(exploit)), 0, "attacker gets nothing");
        assertEq(PT.balanceOf(VICTIM), victimBefore, "victim keeps its PT");
        assertEq(PT.allowance(VICTIM, LEVERAGE_UP), allowanceBefore, "allowance untouched");
        assertEq(allowanceBefore, 20_000e18);
    }

    /// Patched: an honest user still zaps borrow token -> collateral through GenericRoute,
    /// as long as the route goes to one of the zap's own routers.
    function test_patched_genericRouteThroughAllowedRouterStillWorks() public {
        _applyPatch();
        address router = ILeverageUpM(LEVERAGE_UP).uniswapV3Router(); // SwapRouter02 on this deployment
        vm.etch(router, type(MockRouter).runtimeCode);

        address user = makeAddr("user");
        MockERC20 coll = new MockERC20("PT", address(this));
        MockERC20 usdc = new MockERC20("USDC", address(this));
        MockSize size = new MockSize(coll, usdc);
        usdc.mint(user, 1_000e18);
        coll.mint(router, 1_000e18); // router liquidity

        SwapParamsM[] memory swaps = new SwapParamsM[](1);
        swaps[0] = SwapParamsM({
            method: 4,
            data: abi.encode(
                GenericRouteParamsM({
                    router: router,
                    tokenIn: address(usdc),
                    data: abi.encodeCall(MockRouter.swapExactIn, (address(usdc), address(coll), 1_000e18, LEVERAGE_UP))
                })
            )
        });

        vm.startPrank(user);
        usdc.approve(LEVERAGE_UP, 1_000e18);
        ILeverageUpM(LEVERAGE_UP).leverageUpWithSwap(
            address(size), new SellCreditMarketParamsM[](0), address(usdc), 1_000e18, 1e18, 1e18, swaps
        );
        vm.stopPrank();

        assertEq(usdc.balanceOf(user), 0, "user paid 1,000 USDC");
        assertEq(size.collateralToken().balanceOf(user), 1_000e18, "user credited 1,000 PT of collateral");
        assertEq(coll.balanceOf(address(size)), 1_000e18, "market holds the collateral");
        assertEq(coll.balanceOf(LEVERAGE_UP), 0, "zap keeps nothing");
        assertEq(usdc.balanceOf(LEVERAGE_UP), 0, "zap keeps nothing");

        // A GenericRoute to any other target (here the PT token itself) is refused.
        swaps[0].data = abi.encode(GenericRouteParamsM({router: address(coll), tokenIn: address(usdc), data: ""}));
        usdc.mint(user, 1e18);
        vm.startPrank(user);
        usdc.approve(LEVERAGE_UP, 1e18);
        vm.expectRevert(abi.encodeWithSignature("INVALID_ADDRESS(address)", address(coll)));
        ILeverageUpM(LEVERAGE_UP).leverageUpWithSwap(
            address(size), new SellCreditMarketParamsM[](0), address(usdc), 1e18, 1e18, 1e18, swaps
        );
        vm.stopPrank();
    }
}
