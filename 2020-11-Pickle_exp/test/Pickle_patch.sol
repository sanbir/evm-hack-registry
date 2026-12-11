// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {PickleExploit} from "./Pickle_EVMPlayground_exp.sol";

// Patch verification for the Pickle Finance "Evil Jar" exploit (Nov 2020).
//
// The fix (patch/fix.diff): CurveProxyLogic.add_liquidity() requires curveFunctionSig to
// be Curve's add_liquidity(uint256[N],uint256) for the given pool size (N = 2, 3 or 4).
// ControllerV4.swapExactJarForJar() delegatecalls this approved converter with
// caller-chosen calldata; before the fix the converter's `curve.call(...)` let the caller
// make the Controller call ANY function on ANY contract (withdrawAll / earn /
// withdraw(cDAI) on the DAI strategy and jar). The patched runtime in
// patch/runtime/<address>.hex is the patched source compiled with the on-chain
// contract's exact settings; it is built by crypto-training's scripts/build-poc-patch.mjs
// and is the same code the EVM Playground runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2020-11-Pickle_exp --match-path test/Pickle_patch.sol -vv

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function transfer(address, uint256) external returns (bool);
    function transferFrom(address, address, uint256) external returns (bool);
}

interface IPickleJar {
    function deposit(uint256) external;
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function getRatio() external view returns (uint256);
}

interface IControllerV4 {
    function swapExactJarForJar(
        address _fromJar,
        address _toJar,
        uint256 _fromJarAmount,
        uint256 _toJarMinAmount,
        address payable[] calldata _targets,
        bytes[] calldata _data
    ) external returns (uint256);

    function convenienceFee() external view returns (uint256);
}

interface IStrategyBalance {
    function balanceOf() external view returns (uint256);
}

interface ICurveProxyLogic {
    function add_liquidity(
        address curve,
        bytes4 curveFunctionSig,
        uint256 curvePoolSize,
        uint256 curveUnderlyingIndex,
        address underlying
    ) external;
}

/// A minimal 2-coin Curve-style pool that is also its own LP token (1 LP per coin unit).
contract MockCurve2Pool {
    IERC20Min public immutable coin1;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    constructor(IERC20Min _coin1) {
        coin1 = _coin1;
    }

    function add_liquidity(uint256[2] calldata amounts, uint256 minMint) external {
        require(amounts[0] == 0, "coin0 unused");
        require(coin1.transferFrom(msg.sender, address(this), amounts[1]), "pull");
        require(amounts[1] >= minMint, "slippage");
        balanceOf[msg.sender] += amounts[1];
    }

    function approve(address s, uint256 a) external returns (bool) {
        allowance[msg.sender][s] = a;
        return true;
    }

    function transfer(address to, uint256 a) external returns (bool) {
        balanceOf[msg.sender] -= a;
        balanceOf[to] += a;
        return true;
    }

    function transferFrom(address from, address to, uint256 a) external returns (bool) {
        allowance[from][msg.sender] -= a;
        balanceOf[from] -= a;
        balanceOf[to] += a;
        return true;
    }
}

/// A minimal destination jar for the mock pool's LP (1 share per LP).
contract MockJar {
    MockCurve2Pool public immutable token;
    mapping(address => uint256) public balanceOf;

    constructor(MockCurve2Pool _token) {
        token = _token;
    }

    function deposit(uint256 amount) external {
        token.transferFrom(msg.sender, address(this), amount);
        balanceOf[msg.sender] += amount;
    }

    function transfer(address to, uint256 a) external returns (bool) {
        balanceOf[msg.sender] -= a;
        balanceOf[to] += a;
        return true;
    }
}

/// A minimal source jar holding DAI 1:1 (getRatio = 1e18). The real pDAI cannot be used
/// here: the fork-state dump has no pDAI totalSupply slot (the attack never reads it), so
/// its share math reads 0 and a 1,000 DAI deposit would redeem the whole pool.
contract MockDaiJar {
    IERC20Min public immutable token;
    uint8 public constant decimals = 18;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    constructor(IERC20Min _token) {
        token = _token;
    }

    function getRatio() external pure returns (uint256) {
        return 1e18;
    }

    function deposit(uint256 amount) external {
        require(token.transferFrom(msg.sender, address(this), amount), "pull");
        balanceOf[msg.sender] += amount;
    }

    function withdraw(uint256 shares) external {
        balanceOf[msg.sender] -= shares;
        require(token.transfer(msg.sender, shares), "push");
    }

    function approve(address s, uint256 a) external returns (bool) {
        allowance[msg.sender][s] = a;
        return true;
    }

    function transferFrom(address from, address to, uint256 a) external returns (bool) {
        allowance[from][msg.sender] -= a;
        balanceOf[from] -= a;
        balanceOf[to] += a;
        return true;
    }
}

contract PicklePatchTest is Test {
    IControllerV4 constant CONTROLLER_V4 = IControllerV4(0x6847259b2B3A4c17e7c43C54409810aF48bA5210);
    address constant CURVE_PROXY_LOGIC = 0x6186E99D9CFb05E1Fdf1b442178806E81da21dD8;
    address constant STRATEGY = 0xCd892a97951d46615484359355e3Ed88131f829D; // StrategyCmpdDaiV2
    IPickleJar constant P_DAI = IPickleJar(0x6949Bb624E8e8A90F87cD2058139fcd77D2F3F87);
    IERC20Min constant C_DAI = IERC20Min(0x5d3a536E4D6DbD6114cc1Ead35777bAB948E3643);
    IERC20Min constant DAI_TOKEN = IERC20Min(0x6B175474E89094C44Da98b954EedeAC495271d0F);
    // The fork state holds empty stub accounts on this test contract's CREATE addresses
    // (CreateCollision), so everything the test deploys uses CREATE2 with a fixed salt.
    bytes32 constant SALT = bytes32(uint256(0x91c));
    string constant PATCHED_RUNTIME = "patch/runtime/0x6186e99d9cfb05e1fdf1b442178806e81da21dd8.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 11_303_122);
        vm.label(address(CONTROLLER_V4), "ControllerV4");
        vm.label(CURVE_PROXY_LOGIC, "CurveProxyLogic");
        vm.label(STRATEGY, "StrategyCmpdDaiV2");
        vm.label(address(P_DAI), "pDAI");
    }

    function _applyPatch() internal {
        vm.etch(CURVE_PROXY_LOGIC, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: on the original converter the seven payloads walk the strategy's whole
    /// cDAI position to tx.origin (the attacker EOA).
    function test_vulnerable_strategyDrained() public {
        uint256 attackerBefore = C_DAI.balanceOf(tx.origin);
        PickleExploit exploit = new PickleExploit{salt: SALT}();
        exploit.attack();
        uint256 stolen = C_DAI.balanceOf(tx.origin) - attackerBefore;
        emit log_named_decimal_uint("vulnerable: attacker cDAI gained", stolen, 8);
        emit log_named_decimal_uint("vulnerable: strategy balanceOf() (DAI) after", IStrategyBalance(STRATEGY).balanceOf(), 18);
        assertEq(stolen, 95_093_744_179_286_791, "attacker takes 950,937,441.79 cDAI");
        assertEq(C_DAI.balanceOf(STRATEGY), 0, "strategy cDAI emptied");
    }

    /// Patched: the same attack reverts on its first payload; nothing moves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 attackerBefore = C_DAI.balanceOf(tx.origin);
        uint256 stratCdaiBefore = C_DAI.balanceOf(STRATEGY);
        uint256 stratBalBefore = IStrategyBalance(STRATEGY).balanceOf();
        uint256 jarDaiBefore = DAI_TOKEN.balanceOf(address(P_DAI));

        PickleExploit exploit = new PickleExploit{salt: SALT}();
        vm.expectRevert(bytes("!curveFunctionSig"));
        exploit.attack();

        emit log_named_decimal_uint("patched: attacker cDAI gained", C_DAI.balanceOf(tx.origin) - attackerBefore, 8);
        emit log_named_decimal_uint("patched: strategy balanceOf() (DAI)", IStrategyBalance(STRATEGY).balanceOf(), 18);
        emit log_named_decimal_uint("patched: pDAI idle DAI", DAI_TOKEN.balanceOf(address(P_DAI)), 18);
        assertEq(C_DAI.balanceOf(tx.origin), attackerBefore, "attacker gets no cDAI");
        assertEq(C_DAI.balanceOf(STRATEGY), stratCdaiBefore, "strategy cDAI untouched");
        assertEq(IStrategyBalance(STRATEGY).balanceOf(), stratBalBefore, "strategy position untouched");
        assertEq(DAI_TOKEN.balanceOf(address(P_DAI)), jarDaiBefore, "jar DAI untouched");
    }

    /// Patched: the converter's real job still works. A DAI-jar holder migrates through
    /// the real ControllerV4 and the patched CurveProxyLogic into a Curve-style 2-coin
    /// pool with add_liquidity(uint256[2],uint256) and receives the destination jar's shares.
    function test_patched_swapIntoCurvePoolStillWorks() public {
        _applyPatch();
        address alice = makeAddr("alice");
        uint256 amount = 1_000 ether;
        deal(address(DAI_TOKEN), alice, amount);

        MockDaiJar fromJar = new MockDaiJar{salt: SALT}(DAI_TOKEN);
        MockCurve2Pool pool = new MockCurve2Pool{salt: SALT}(DAI_TOKEN);
        MockJar toJar = new MockJar{salt: SALT}(pool);

        vm.startPrank(alice);
        DAI_TOKEN.approve(address(fromJar), amount);
        fromJar.deposit(amount);
        fromJar.approve(address(CONTROLLER_V4), amount);

        address payable[] memory targets = new address payable[](1);
        targets[0] = payable(CURVE_PROXY_LOGIC);
        bytes[] memory data = new bytes[](1);
        data[0] = abi.encodeWithSelector(
            ICurveProxyLogic.add_liquidity.selector,
            address(pool),
            bytes4(keccak256("add_liquidity(uint256[2],uint256)")),
            2,
            1,
            address(DAI_TOKEN)
        );
        uint256 controllerDaiBefore = DAI_TOKEN.balanceOf(address(CONTROLLER_V4));
        uint256 got = CONTROLLER_V4.swapExactJarForJar(address(fromJar), address(toJar), amount, 0, targets, data);
        vm.stopPrank();

        emit log_named_decimal_uint("patched: source jar shares swapped", amount, 18);
        emit log_named_decimal_uint("patched: destination jar shares received", got, 18);
        assertEq(fromJar.balanceOf(alice), 0, "source shares spent");
        assertEq(toJar.balanceOf(alice), got, "alice holds the new jar shares");
        // The convenience fee (convenienceFee / 100000) goes to devfund + treasury; the rest
        // is added to the pool. (In this fork-state dump convenienceFee reads 0.)
        uint256 fee = (amount * CONTROLLER_V4.convenienceFee()) / 100_000;
        emit log_named_uint("patched: controller convenienceFee", CONTROLLER_V4.convenienceFee());
        assertEq(got, amount - fee, "all DAI net of the fee reaches the destination jar as LP");
        assertEq(DAI_TOKEN.balanceOf(address(pool)), got, "the Curve-style pool holds the DAI");
        assertEq(DAI_TOKEN.balanceOf(address(CONTROLLER_V4)), controllerDaiBefore, "nothing left in the Controller");
    }

    /// Patched: a selector that does not match the pool size is rejected too.
    function test_patched_rejectsMismatchedPoolSize() public {
        _applyPatch();
        vm.expectRevert(bytes("!curveFunctionSig"));
        ICurveProxyLogic(CURVE_PROXY_LOGIC).add_liquidity(
            address(0xBEEF), bytes4(keccak256("add_liquidity(uint256[2],uint256)")), 3, 0, address(DAI_TOKEN)
        );
    }
}
