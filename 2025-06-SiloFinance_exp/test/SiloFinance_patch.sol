// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import "./SiloFinance_exp.sol";

// Patch verification for the Silo Finance leverage-helper exploit (June 2025).
//
// The fix (patch/fix.diff) is Silo's own commit fb9b013 "silo-core: fix leverage (#1434)":
// the caller-chosen `exchangeProxy.call(swapCallData)` no longer runs inside the leverage
// helper (which holds users' debt-share receive approvals and ERC-20 approvals). The
// helper hands the sell tokens to a separate GeneralSwapModule that holds no approvals,
// and the module makes the call. Etch adaptation: Silo creates the module in the
// constructor (immutable SWAP_MODULE); the patched helper creates the same module with
// CREATE2 on first use instead.
//
// The patched runtime in patch/runtime/<address>.hex is the patched source (patch/src/...)
// compiled with the on-chain contract's exact compiler settings, immutables carried over;
// it is built by crypto-training's scripts/build-poc-patch.mjs and is the same code the
// EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2025-06-SiloFinance_exp --match-path test/SiloFinance_patch.sol -vv

address constant DEBT_SHARE_TOKEN = 0x0a437aB5Cb5fE60ed4aE827D54bD0e5753f46Acb; // WETH Silo debt shares

interface ILeverageHelperPatched {
    function SWAP_MODULE() external view returns (address);
    function calculateLeverageFee(uint256 amount) external view returns (uint256);
}

interface IShareDebtToken1356 {
    /// _receiveAllowances[owner][recipient]: how much debt `owner` (the spender that borrows)
    /// may mint to `recipient` (the borrower who approved it).
    function receiveAllowance(address owner, address recipient) external view returns (uint256);
}

/// The PoC's exploit contract plus a `transfer` stub, so its fake sell token can be handed to
/// the patched helper's swap module. This lets the forged `Silo.borrow` call actually run
/// (from the module) and shows where the real defense bites.
contract SiloFinanceAttackWithTransfer is SiloFinanceAttack {
    constructor(address receiver) SiloFinanceAttack(receiver) {}

    function transfer(address, uint256) external pure returns (bool) {
        return true;
    }
}

// ---------------------------------------------------------------------------------------
// A minimal Silo-like market for the honest-user test (the fork state holds no DEX and no
// collateral token, so a real leverage round trip cannot run on it).
// ---------------------------------------------------------------------------------------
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
        if (allowance[from][msg.sender] != type(uint256).max) allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract MockSiloConfig {
    address public silo0;
    address public silo1;

    function setSilos(address s0, address s1) external {
        silo0 = s0;
        silo1 = s1;
    }

    function getSilos() external view returns (address, address) {
        return (silo0, silo1);
    }
}

contract MockSilo {
    MockToken public immutable token;
    MockSiloConfig public immutable cfg;
    mapping(address => uint256) public collateralOf;
    mapping(address => uint256) public debtOf;
    // borrower => spender => amount (Silo's debt-share "receive approval")
    mapping(address => mapping(address => uint256)) public borrowAllowance;

    constructor(MockToken t, MockSiloConfig c) {
        token = t;
        cfg = c;
    }

    function asset() external view returns (address) {
        return address(token);
    }

    function config() external view returns (address) {
        return address(cfg);
    }

    function setBorrowAllowance(address spender, uint256 amount) external {
        borrowAllowance[msg.sender][spender] = amount;
    }

    function deposit(uint256 assets, address receiver, uint8) external returns (uint256) {
        token.transferFrom(msg.sender, address(this), assets);
        collateralOf[receiver] += assets;
        return assets;
    }

    function borrow(uint256 assets, address receiver, address borrower) external returns (uint256) {
        if (msg.sender != borrower) {
            require(borrowAllowance[borrower][msg.sender] >= assets, "AmountExceedsAllowance");
            borrowAllowance[borrower][msg.sender] -= assets;
        }
        debtOf[borrower] += assets;
        token.transfer(receiver, assets);
        return assets;
    }

    function flashLoan(IERC3156FlashBorrower1356 receiver, address t, uint256 amount, bytes calldata data)
        external
        returns (bool)
    {
        require(t == address(token), "token");
        token.transfer(address(receiver), amount);
        require(
            receiver.onFlashLoan(msg.sender, t, amount, 0, data) == keccak256("ERC3156FlashBorrower.onFlashLoan"),
            "callback"
        );
        token.transferFrom(address(receiver), address(this), amount);
        return true;
    }
}

/// 1:1 "DEX": pulls `amountIn` of sellToken from the caller and pays the same amount of buyToken.
contract MockExchange {
    function swap(MockToken sellToken, MockToken buyToken, uint256 amountIn) external {
        sellToken.transferFrom(msg.sender, address(this), amountIn);
        buyToken.transfer(msg.sender, amountIn);
    }
}

contract SiloFinancePatchTest is Test {
    // The fork state holds a 1-byte account at this test contract's first CREATE address
    // (0x5615…b72f), so plain `new` hits CreateCollision; deploy with CREATE2 instead.
    bytes32 constant SALT = bytes32(0);
    string constant PATCHED_RUNTIME = "patch/runtime/0xcbee4617abf667830fe3ee7dc8d6f46380829df9.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 22_781_961);
        vm.roll(22_781_962);
        vm.warp(0x685c038b);
        vm.label(SILO_LEVERAGE_HELPER, "Silo leverage helper");
        vm.label(WETH_SILO, "WETH Silo");
        vm.label(COLLATERAL_BORROWER, "Collateral borrower");
    }

    function _applyPatch() internal {
        vm.etch(SILO_LEVERAGE_HELPER, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _victimDebt() internal view returns (uint256) {
        return IERC20(DEBT_SHARE_TOKEN).balanceOf(COLLATERAL_BORROWER);
    }

    /// Control: on the original helper the attack borrows 224 WETH against the victim.
    function test_vulnerable_borrowsAgainstVictim() public {
        uint256 wethBefore = IERC20(WETH_TOKEN).balanceOf(ATTACKER);
        uint256 debtBefore = _victimDebt();

        SiloFinanceAttack attack = new SiloFinanceAttack{salt: SALT}(ATTACKER);
        vm.prank(ATTACKER);
        attack.execute();

        uint256 gained = IERC20(WETH_TOKEN).balanceOf(ATTACKER) - wethBefore;
        uint256 newDebt = _victimDebt() - debtBefore;
        emit log_named_decimal_uint("vulnerable: attacker WETH gained", gained, 18);
        emit log_named_decimal_uint("vulnerable: victim debt shares added", newDebt, 18);
        assertEq(gained, BORROW_AMOUNT, "attacker receives 224 WETH");
        assertEq(newDebt, HISTORICAL_DEBT_SHARES, "victim is charged the debt");
    }

    /// The same attack against the patched helper reverts; nobody's balances move.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 wethBefore = IERC20(WETH_TOKEN).balanceOf(ATTACKER);
        uint256 siloWethBefore = IERC20(WETH_TOKEN).balanceOf(WETH_SILO);
        uint256 debtBefore = _victimDebt();

        SiloFinanceAttack attack = new SiloFinanceAttack{salt: SALT}(ATTACKER);
        vm.prank(ATTACKER);
        // The patched helper must hand the (fake) sell token to its swap module first; the
        // attacker's fake token has no transfer(), so OpenZeppelin's SafeERC20 reverts with
        // Errors.FailedCall() before any external "swap" call is made.
        vm.expectRevert(abi.encodeWithSignature("FailedCall()"));
        attack.execute();

        emit log_named_decimal_uint("patched: attacker WETH", IERC20(WETH_TOKEN).balanceOf(ATTACKER), 18);
        emit log_named_decimal_uint("patched: victim debt shares", _victimDebt(), 18);
        assertEq(IERC20(WETH_TOKEN).balanceOf(ATTACKER), wethBefore, "attacker gains nothing");
        assertEq(IERC20(WETH_TOKEN).balanceOf(WETH_SILO), siloWethBefore, "WETH Silo keeps its liquidity");
        assertEq(_victimDebt(), debtBefore, "no debt booked to the victim");
    }

    /// An attacker who adapts (gives the fake token a transfer()) gets the forged borrow to run,
    /// but from the swap module, which no borrower ever approved: Silo rejects it.
    function test_patched_adaptedAttackHasNoBorrowAllowance() public {
        _applyPatch();
        address module = ILeverageHelperPatched(SILO_LEVERAGE_HELPER).SWAP_MODULE();
        emit log_named_address("patched: swap module", module);
        emit log_named_uint(
            "victim receive approval -> helper",
            IShareDebtToken1356(DEBT_SHARE_TOKEN).receiveAllowance(SILO_LEVERAGE_HELPER, COLLATERAL_BORROWER)
        );
        emit log_named_uint(
            "victim receive approval -> module",
            IShareDebtToken1356(DEBT_SHARE_TOKEN).receiveAllowance(module, COLLATERAL_BORROWER)
        );
        uint256 wethBefore = IERC20(WETH_TOKEN).balanceOf(ATTACKER);
        uint256 debtBefore = _victimDebt();

        SiloFinanceAttackWithTransfer attack = new SiloFinanceAttackWithTransfer{salt: SALT}(ATTACKER);
        vm.prank(ATTACKER);
        vm.expectRevert(abi.encodeWithSignature("AmountExceedsAllowance()"));
        attack.execute();

        assertEq(IERC20(WETH_TOKEN).balanceOf(ATTACKER), wethBefore, "attacker gains nothing");
        assertEq(_victimDebt(), debtBefore, "no debt booked to the victim");
    }

    /// The patched helper still opens a leverage position for an honest user: the swap runs
    /// through the module, the bought collateral comes back, is deposited, and the flash loan
    /// is repaid by borrowing on the user's behalf.
    function test_patched_honestLeverageStillWorks() public {
        _applyPatch();
        MockToken collateralToken = new MockToken{salt: bytes32(uint256(1))}();
        MockToken debtToken = new MockToken{salt: bytes32(uint256(2))}();
        MockSiloConfig cfg = new MockSiloConfig{salt: SALT}();
        MockSilo collateralSilo = new MockSilo{salt: bytes32(uint256(1))}(collateralToken, cfg);
        MockSilo debtSilo = new MockSilo{salt: bytes32(uint256(2))}(debtToken, cfg);
        cfg.setSilos(address(collateralSilo), address(debtSilo));
        MockExchange exchange = new MockExchange{salt: SALT}();
        collateralToken.mint(address(exchange), 100 ether);
        debtToken.mint(address(debtSilo), 100 ether);

        address user = makeAddr("user");
        collateralToken.mint(user, 1 ether);

        vm.startPrank(user);
        collateralToken.approve(SILO_LEVERAGE_HELPER, 1 ether);
        debtSilo.setBorrowAllowance(SILO_LEVERAGE_HELPER, 1 ether);

        ILeverageHelper1356.FlashArgs memory flashArgs =
            ILeverageHelper1356.FlashArgs({flashloanTarget: address(debtSilo), amount: 1 ether});
        SiloFinanceAttack.SwapArgs memory swapArgs = SiloFinanceAttack.SwapArgs({
            exchangeProxy: address(exchange),
            sellToken: address(debtToken),
            buyToken: address(collateralToken),
            allowanceTarget: address(exchange),
            swapCallData: abi.encodeCall(MockExchange.swap, (debtToken, collateralToken, 1 ether))
        });
        ILeverageHelper1356.DepositArgs memory depositArgs =
            ILeverageHelper1356.DepositArgs({silo: address(collateralSilo), amount: 1 ether, collateralType: 1});

        ILeverageHelper1356(SILO_LEVERAGE_HELPER).openLeveragePosition(flashArgs, abi.encode(swapArgs), depositArgs);
        vm.stopPrank();

        uint256 fee = ILeverageHelperPatched(SILO_LEVERAGE_HELPER).calculateLeverageFee(2 ether);
        address module = ILeverageHelperPatched(SILO_LEVERAGE_HELPER).SWAP_MODULE();
        emit log_named_decimal_uint("honest: collateral deposited for user", collateralSilo.collateralOf(user), 18);
        emit log_named_decimal_uint("honest: debt of user", debtSilo.debtOf(user), 18);
        emit log_named_decimal_uint("honest: leverage fee", fee, 18);

        assertEq(collateralSilo.collateralOf(user), 2 ether - fee, "1 own + 1 swapped collateral deposited (2x)");
        assertEq(debtSilo.debtOf(user), 1 ether, "user borrows exactly the flash loan");
        assertEq(debtToken.balanceOf(address(debtSilo)), 99 ether, "flash loan repaid; 1 borrowed out");
        assertGt(module.code.length, 0, "swap module deployed");
        assertEq(collateralToken.balanceOf(module) + debtToken.balanceOf(module), 0, "module keeps nothing");
        assertEq(debtToken.balanceOf(SILO_LEVERAGE_HELPER), 0, "helper keeps no debt token");
        assertEq(collateralToken.balanceOf(SILO_LEVERAGE_HELPER), 0, "helper keeps no collateral token");
    }
}
