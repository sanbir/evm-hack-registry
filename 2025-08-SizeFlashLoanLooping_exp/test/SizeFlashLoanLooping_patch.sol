// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {
    SizeFlashLoanLoopingAttack,
    IFlashLoanLoopingV17,
    VICTIM,
    FLASH_LOAN_LOOPING,
    PENDLE_PT,
    WETH_TOKEN,
    PT_AMOUNT,
    WETH_DUST
} from "./2025-08-SizeFlashLoanLooping.sol";

// Patch verification for the Size FlashLoanLoopingV1_7 GenericRoute exploit (Aug 2025).
//
// The fix (patch/fix.diff): DexSwap._executeSwapStep() rejects SwapMethod.GenericRoute with
// INVALID_SWAP_METHOD() and _swapGenericRoute() (the caller-chosen router.call(data)) is
// removed, as in Size's post-incident FlashLoanLooping redeploy, whose swap layer has no
// generic route. patch/runtime/<address>.hex is the patched source compiled with the on-chain
// contract's exact compiler settings, immutables carried over; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// The attack is the Playground's exploit contract (test/2025-08-SizeFlashLoanLooping.sol), the
// same code as the attack contract in test/SizeFlashLoanLooping_exp.sol. It is deployed with
// CREATE2 because the fork state already holds code at this test contract's first CREATE address.
//
// Run offline: _shared/run_poc.sh 2025-08-SizeFlashLoanLooping_exp --match-path test/SizeFlashLoanLooping_patch.sol -vv

interface IERC20Like {
    function balanceOf(address) external view returns (uint256);
    function allowance(address, address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function transfer(address, uint256) external returns (bool);
    function transferFrom(address, address, uint256) external returns (bool);
}

interface IDexSwapView {
    function uniswapV2Router() external view returns (address);
}

/// Minimal mintable token for the honest-user flow (collateral token of the stand-in market).
contract MockToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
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
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

/// Stand-in for the Uniswap V2 router (the fork state only holds the accounts the exploit
/// touched). Etched at the periphery's immutable uniswapV2Router address; swaps 1:1 by pulling
/// path[0] and minting path[last] (a MockToken).
contract MockUniswapV2Router {
    function swapExactTokensForTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256
    ) external returns (uint256[] memory amounts) {
        require(amountIn >= amountOutMin, "slippage");
        IERC20Like(path[0]).transferFrom(msg.sender, address(this), amountIn);
        MockToken(path[path.length - 1]).mint(to, amountIn);
        amounts = new uint256[](2);
        amounts[0] = amountIn;
        amounts[1] = amountIn;
    }
}

/// Stand-in for a Size market: deposit / sellCreditMarketOnBehalfOf / withdraw via a
/// delegatecall multicall (msg.sender preserved, as in Size), plus the views the periphery's
/// leverage check reads. Collateral and debt are tracked in two MockTokens it mints.
contract MockSizeMarket {
    struct DepositParams {
        address token;
        uint256 amount;
        address to;
    }

    struct WithdrawParams {
        address token;
        uint256 amount;
        address to;
    }

    struct SellCreditMarketParams {
        address lender;
        uint256 creditPositionId;
        uint256 amount;
        uint256 tenor;
        uint256 deadline;
        uint256 maxAPR;
        bool exactAmountIn;
    }

    struct SellCreditMarketOnBehalfOfParams {
        SellCreditMarketParams params;
        address onBehalfOf;
        address recipient;
    }

    address public immutable underlyingCollateral;
    address public immutable underlyingBorrow;
    MockToken public immutable collateralToken = new MockToken(); // user's deposited collateral
    MockToken public immutable debtToken = new MockToken(); // user's debt
    mapping(address => uint256) public borrowBalance; // deposited / borrowed cash per account

    constructor(address _collateral, address _borrow) {
        underlyingCollateral = _collateral;
        underlyingBorrow = _borrow;
    }

    function deposit(DepositParams calldata p) external payable {
        IERC20Like(p.token).transferFrom(msg.sender, address(this), p.amount);
        if (p.token == underlyingCollateral) collateralToken.mint(p.to, p.amount);
        else borrowBalance[p.to] += p.amount;
    }

    function sellCreditMarketOnBehalfOf(SellCreditMarketOnBehalfOfParams calldata p) external payable {
        debtToken.mint(p.onBehalfOf, p.params.amount);
        borrowBalance[p.recipient] += p.params.amount;
    }

    function withdraw(WithdrawParams calldata p) external payable {
        uint256 amount = p.amount > borrowBalance[msg.sender] ? borrowBalance[msg.sender] : p.amount;
        borrowBalance[msg.sender] -= amount;
        IERC20Like(p.token).transfer(p.to, amount);
    }

    function multicall(bytes[] calldata calls) external payable returns (bytes[] memory results) {
        results = new bytes[](calls.length);
        for (uint256 i = 0; i < calls.length; i++) {
            (bool ok, bytes memory r) = address(this).delegatecall(calls[i]);
            require(ok, "multicall");
            results[i] = r;
        }
    }

    function data()
        external
        view
        returns (uint256, uint256, address, address, address, address, address, address)
    {
        return (0, 0, underlyingCollateral, underlyingBorrow, address(collateralToken), address(0), address(debtToken), address(0));
    }

    // 1 borrow token = 1 collateral token
    function debtTokenAmountToCollateralTokenAmount(uint256 debt) external pure returns (uint256) {
        return debt;
    }
}

contract SizeFlashLoanLoopingPatchTest is Test {
    struct UniswapV2Params { // DexSwap's UniswapV2Params
        uint256 amountIn;
        uint256 amountOutMin;
        address[] path;
        address to;
        uint256 deadline;
    }

    string constant PATCHED_RUNTIME = "patch/runtime/0x4b356dc596dd508836bd9e8fe5acad81f8cf9019.hex";
    bytes4 constant INVALID_SWAP_METHOD = bytes4(keccak256("INVALID_SWAP_METHOD()"));
    address constant AWETH = 0x4d5F47FA6A74757f35C14fD3a6Ef8E3C9BC514E8; // Aave v3 aEthWETH

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 23_146_022);
        vm.label(VICTIM, "Victim");
        vm.label(FLASH_LOAN_LOOPING, "Size FlashLoanLoopingV1_7");
        vm.label(PENDLE_PT, "Pendle PT");
        vm.label(WETH_TOKEN, "WETH");
    }

    function _applyPatch() internal {
        vm.etch(FLASH_LOAN_LOOPING, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _deployExploit() internal returns (SizeFlashLoanLoopingAttack exploit) {
        exploit = new SizeFlashLoanLoopingAttack{salt: bytes32(uint256(0x5155))}();
        vm.deal(address(exploit), WETH_DUST);
    }

    /// Control: on the original code the attack pulls the victim's PT through its allowance.
    function test_vulnerable_allowanceDrained() public {
        uint256 victimBefore = IERC20Like(PENDLE_PT).balanceOf(VICTIM);
        SizeFlashLoanLoopingAttack exploit = _deployExploit();
        exploit.run();

        emit log_named_decimal_uint("vulnerable: attacker PT", IERC20Like(PENDLE_PT).balanceOf(address(exploit)), 18);
        emit log_named_decimal_uint("vulnerable: victim PT lost", victimBefore - IERC20Like(PENDLE_PT).balanceOf(VICTIM), 18);
        assertEq(IERC20Like(PENDLE_PT).balanceOf(address(exploit)), PT_AMOUNT, "attacker holds the victim's PT");
        assertEq(victimBefore - IERC20Like(PENDLE_PT).balanceOf(VICTIM), PT_AMOUNT, "victim lost its PT");
    }

    /// The patched contract: the same attack reverts at the GenericRoute step; nothing moves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 victimBefore = IERC20Like(PENDLE_PT).balanceOf(VICTIM);
        uint256 allowanceBefore = IERC20Like(PENDLE_PT).allowance(VICTIM, FLASH_LOAN_LOOPING);
        SizeFlashLoanLoopingAttack exploit = _deployExploit();

        vm.expectRevert(INVALID_SWAP_METHOD);
        exploit.run();

        emit log_named_decimal_uint("patched: attacker PT", IERC20Like(PENDLE_PT).balanceOf(address(exploit)), 18);
        emit log_named_decimal_uint("patched: victim PT", IERC20Like(PENDLE_PT).balanceOf(VICTIM), 18);
        assertEq(IERC20Like(PENDLE_PT).balanceOf(address(exploit)), 0, "attacker gets no PT");
        assertEq(IERC20Like(PENDLE_PT).balanceOf(VICTIM), victimBefore, "victim keeps its PT");
        assertEq(
            IERC20Like(PENDLE_PT).allowance(VICTIM, FLASH_LOAN_LOOPING), allowanceBefore, "allowance not spent"
        );
    }

    /// The patch keeps the zap working: an honest user loops with a typed (Uniswap V2) swap step.
    /// Real flash loan from Aave at the fork block; the DEX router and Size market are stand-ins
    /// because the offline fork state only holds what the exploit touched.
    function test_patched_loopWithTypedSwapStillWorks() public {
        _applyPatch();
        address user = makeAddr("user");
        // CREATE2 everywhere: the fork state already has code at this contract's CREATE addresses.
        MockToken coll = new MockToken{salt: bytes32(uint256(1))}();
        MockSizeMarket market = new MockSizeMarket{salt: bytes32(uint256(2))}(address(coll), WETH_TOKEN);
        vm.etch(
            IDexSwapView(FLASH_LOAN_LOOPING).uniswapV2Router(),
            address(new MockUniswapV2Router{salt: bytes32(uint256(3))}()).code
        );

        // The user already has 2 COLL of collateral in the market; the market has 10 WETH to lend.
        coll.mint(user, 2 ether);
        vm.startPrank(user);
        coll.approve(address(market), 2 ether);
        market.deposit(MockSizeMarket.DepositParams({token: address(coll), amount: 2 ether, to: user}));
        vm.stopPrank();
        deal(WETH_TOKEN, address(market), 10 ether);

        // Flash-loan 1 WETH, swap it to 1 COLL, deposit it, borrow 1.01 WETH, repay Aave.
        address[] memory path = new address[](2);
        path[0] = WETH_TOKEN;
        path[1] = address(coll);
        bytes memory v2 = abi.encode(
            UniswapV2Params({amountIn: 1 ether, amountOutMin: 1 ether, path: path, to: FLASH_LOAN_LOOPING, deadline: block.timestamp})
        );
        IFlashLoanLoopingV17.SwapParams[] memory swaps = new IFlashLoanLoopingV17.SwapParams[](1);
        swaps[0] = IFlashLoanLoopingV17.SwapParams({method: IFlashLoanLoopingV17.SwapMethod.UniswapV2, data: v2});
        IFlashLoanLoopingV17.SellCreditMarketParams[] memory sells = new IFlashLoanLoopingV17.SellCreditMarketParams[](1);
        sells[0] = IFlashLoanLoopingV17.SellCreditMarketParams({
            lender: address(0xBEEF),
            creditPositionId: type(uint256).max,
            amount: 1.01 ether,
            tenor: 30 days,
            deadline: block.timestamp,
            maxAPR: type(uint256).max,
            exactAmountIn: false
        });

        uint256 aWethBefore = IERC20Like(WETH_TOKEN).balanceOf(AWETH);
        uint256 peripheryWethBefore = IERC20Like(WETH_TOKEN).balanceOf(FLASH_LOAN_LOOPING);
        vm.prank(user);
        IFlashLoanLoopingV17(FLASH_LOAN_LOOPING).loopPositionWithFlashLoan(
            IFlashLoanLoopingV17.LoopParamsV17({
                sizeMarket: address(market),
                collateralToken: address(coll),
                borrowToken: WETH_TOKEN,
                flashLoanAmountBorrowToken: 1 ether,
                sellCreditMarketParamsArray: sells,
                swapParamsArray: swaps,
                targetLeveragePercent: 1.5e18
            })
        );

        uint256 premium = IERC20Like(WETH_TOKEN).balanceOf(AWETH) - aWethBefore;
        emit log_named_decimal_uint("patched: user collateral", market.collateralToken().balanceOf(user), 18);
        emit log_named_decimal_uint("patched: user debt", market.debtToken().balanceOf(user), 18);
        emit log_named_decimal_uint("patched: Aave flash-loan premium received", premium, 18);
        emit log_named_decimal_uint("patched: remainder credited to user", market.borrowBalance(user), 18);
        assertEq(market.collateralToken().balanceOf(user), 3 ether, "swapped collateral deposited for the user");
        assertEq(market.debtToken().balanceOf(user), 1.01 ether, "debt opened for the user");
        assertGt(premium, 0, "Aave repaid with premium");
        assertEq(
            market.borrowBalance(user),
            peripheryWethBefore + 1.01 ether - 1 ether - premium,
            "remainder returned to the user"
        );
        assertEq(IERC20Like(WETH_TOKEN).balanceOf(FLASH_LOAN_LOOPING), 0, "periphery keeps nothing");
    }
}
