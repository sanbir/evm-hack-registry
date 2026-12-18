// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import {
    PendleReflector,
    ATTACKER,
    REFLECTOR,
    PENDLE_ROUTER,
    PT_MPENDLE,
    PT_STK_EPENDLE,
    ApproxParams,
    FillOrderParams,
    LimitOrderData,
    IPendleReflector,
    IPendleActionSwapYTV3
} from "./2025-08-PendleReflector.sol";

// Patch verification for Pendle Reflector (Arbitrum, Aug 2025).
//
// The fix (patch/fix.diff): before Reflector lets a caller-supplied `market` decide which
// token it spends (_scaleSyInput -> readTokens() -> balanceOf(Reflector)), it asks Pendle's
// Arbitrum market factories whether that market is registered (isValidMarket) and reverts
// with INVALID_MARKET otherwise. In the token-input branches, where the caller names the token
// (TokenInput.tokenIn) rather than the market, the token must also be one the registered
// market's SY takes directly (no aggregator route to a caller-chosen pendleSwap), else
// INVALID_TOKEN_IN. The patched runtime in patch/runtime/<address>.hex is the
// patched source (patch/src/...) compiled with the on-chain contract's exact compiler
// settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is the same
// code the EVM Playground runs in "Patched" mode.
//
// The attack is the Playground's exploit contract (test/2025-08-PendleReflector.sol), the
// same forged market + limit router as test/PendleReflector_exp.sol.
//
// Run offline: _shared/run_poc.sh 2025-08-PendleReflector_exp --match-path test/PendleReflector_patch.sol -vv

interface IERC20Bal {
    function balanceOf(address) external view returns (uint256);
    function allowance(address, address) external view returns (uint256);
}

/// Stand-in SY token of a registered market (the sparse fork state holds no real market).
contract TestSY {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    mapping(address => bool) public isValidTokenIn;

    function setValidTokenIn(address token) external {
        isValidTokenIn[token] = true;
    }

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }
}

/// Stand-in for a Pendle market created by a Pendle market factory.
contract TestMarket {
    address public immutable sy;

    constructor(address sy_) {
        sy = sy_;
    }

    function readTokens() external view returns (address SY, address PT, address YT) {
        return (sy, address(0xBEEF1), address(0xBEEF2));
    }
}

contract PendleReflectorPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x5039da22e5126e7c4e9284376116716a91782faf.hex";
    address constant MARKET_FACTORY_V5 = 0xd29e76c6F15ada0150D10A1D3f45aCCD2098283B;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8547", 363_776_990);
        vm.label(REFLECTOR, "Pendle Reflector");
        vm.label(PENDLE_ROUTER, "Pendle Router");
        vm.label(PT_MPENDLE, "PT-mPendle-27MAR2025");
        vm.label(PT_STK_EPENDLE, "PT-stk-EPendle-27MAR2025");
    }

    function _applyPatch() internal {
        vm.etch(REFLECTOR, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _deployExploit() internal returns (PendleReflector exploit) {
        // CREATE2: the fork state already has an account at this test's first CREATE address.
        exploit = new PendleReflector{salt: bytes32(uint256(1))}();
    }

    /// Control: the unpatched Reflector loses both PT balances to the attacker.
    function test_vulnerable_exploitDrainsReflector() public {
        uint256 mBefore = IERC20Bal(PT_MPENDLE).balanceOf(REFLECTOR);
        uint256 sBefore = IERC20Bal(PT_STK_EPENDLE).balanceOf(REFLECTOR);
        uint256 mAtt = IERC20Bal(PT_MPENDLE).balanceOf(ATTACKER);
        uint256 sAtt = IERC20Bal(PT_STK_EPENDLE).balanceOf(ATTACKER);
        assertGt(mBefore, 0);
        assertGt(sBefore, 0);

        _deployExploit().attack();

        emit log_named_decimal_uint("vulnerable: attacker PT-mPendle gained", IERC20Bal(PT_MPENDLE).balanceOf(ATTACKER) - mAtt, 18);
        emit log_named_decimal_uint("vulnerable: attacker PT-stk-EPendle gained", IERC20Bal(PT_STK_EPENDLE).balanceOf(ATTACKER) - sAtt, 18);
        assertEq(IERC20Bal(PT_MPENDLE).balanceOf(REFLECTOR), 0, "PT-mPendle drained");
        assertEq(IERC20Bal(PT_STK_EPENDLE).balanceOf(REFLECTOR), 0, "PT-stk-EPendle drained");
        // >=: the fake fill() sweeps the Router's whole PT balance, which may include Router dust.
        assertGe(IERC20Bal(PT_MPENDLE).balanceOf(ATTACKER) - mAtt, mBefore, "attacker got all PT-mPendle");
        assertGe(IERC20Bal(PT_STK_EPENDLE).balanceOf(ATTACKER) - sAtt, sBefore, "attacker got all PT-stk-EPendle");
    }

    /// The same attack against the patched Reflector reverts; nothing moves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 mBefore = IERC20Bal(PT_MPENDLE).balanceOf(REFLECTOR);
        uint256 sBefore = IERC20Bal(PT_STK_EPENDLE).balanceOf(REFLECTOR);
        uint256 mAtt = IERC20Bal(PT_MPENDLE).balanceOf(ATTACKER);
        uint256 sAtt = IERC20Bal(PT_STK_EPENDLE).balanceOf(ATTACKER);

        PendleReflector exploit = _deployExploit();
        vm.expectRevert(bytes("INVALID_MARKET"));
        exploit.attack();

        emit log_named_decimal_uint("patched: Reflector PT-mPendle kept", IERC20Bal(PT_MPENDLE).balanceOf(REFLECTOR), 18);
        emit log_named_decimal_uint("patched: Reflector PT-stk-EPendle kept", IERC20Bal(PT_STK_EPENDLE).balanceOf(REFLECTOR), 18);
        assertEq(IERC20Bal(PT_MPENDLE).balanceOf(REFLECTOR), mBefore, "PT-mPendle stays in Reflector");
        assertEq(IERC20Bal(PT_STK_EPENDLE).balanceOf(REFLECTOR), sBefore, "PT-stk-EPendle stays in Reflector");
        assertEq(IERC20Bal(PT_MPENDLE).balanceOf(ATTACKER), mAtt, "attacker gets no PT-mPendle");
        assertEq(IERC20Bal(PT_STK_EPENDLE).balanceOf(ATTACKER), sAtt, "attacker gets no PT-stk-EPendle");
        assertEq(IERC20Bal(PT_MPENDLE).allowance(REFLECTOR, PENDLE_ROUTER), 0, "Router never approved for the PT");
    }

    /// A market that a Pendle factory registered still works: Reflector scales exactSyIn to
    /// its own SY balance, approves the Router for that SY and forwards the call unchanged.
    function test_patched_registeredMarketStillReflects() public {
        _applyPatch();
        TestSY sy = new TestSY{salt: bytes32(uint256(2))}();
        TestMarket market = new TestMarket{salt: bytes32(uint256(3))}(address(sy));
        sy.mint(REFLECTOR, 123e18);

        // The registry answer of the real factory for a market it created.
        vm.mockCall(
            MARKET_FACTORY_V5, abi.encodeWithSignature("isValidMarket(address)", address(market)), abi.encode(true)
        );

        address user = makeAddr("user");
        ApproxParams memory guess = ApproxParams(0, type(uint256).max, 0, 256, 1e14);
        LimitOrderData memory limit;
        bytes memory input = abi.encodeCall(
            IPendleActionSwapYTV3.swapExactSyForYt, (user, address(market), 1, 7, guess, limit)
        );
        bytes memory forwarded = abi.encodeCall(
            IPendleActionSwapYTV3.swapExactSyForYt, (user, address(market), 123e18, 7, guess, limit)
        );

        // Stand-in for the Router's swap (no real market exists in the fork state).
        vm.mockCall(PENDLE_ROUTER, forwarded, abi.encode(uint256(456e18), uint256(1e18)));
        vm.expectCall(PENDLE_ROUTER, forwarded);
        bytes memory result = IPendleReflector(REFLECTOR).reflect(input);

        (uint256 netYtOut,) = abi.decode(result, (uint256, uint256));
        assertEq(netYtOut, 456e18, "Router result is returned");
        assertEq(sy.allowance(REFLECTOR, PENDLE_ROUTER), type(uint256).max, "Router approved for the SY");
    }

    /// Token-input path, unregistered market: refused before the TokenInput is used.
    function test_patched_tokenPathRejectsUnregisteredMarket() public {
        _applyPatch();
        TestMarket market = new TestMarket{salt: bytes32(uint256(4))}(PT_MPENDLE);
        TokenInput memory inp = _tokenInput(PT_MPENDLE, PT_MPENDLE, address(0), 0);
        vm.expectRevert(bytes("INVALID_MARKET"));
        IPendleReflector(REFLECTOR).reflect(_swapExactTokenForPt(address(market), inp));
    }

    /// Token-input path, REGISTERED market, tokenIn = Reflector's PT. On the original code (and with
    /// a market check alone) Reflector would set netTokenIn to its whole PT balance, approve the
    /// Router for it, and the Router's aggregator branch would transfer it to the caller-chosen
    /// pendleSwap. The patched Reflector refuses any token the market's SY does not take directly.
    function test_patched_tokenPathRejectsTokenOutsideMarketSY() public {
        _applyPatch();
        TestSY sy = new TestSY{salt: bytes32(uint256(5))}();
        TestMarket market = new TestMarket{salt: bytes32(uint256(6))}(address(sy));
        sy.setValidTokenIn(address(sy)); // the SY takes some other token, never the PT
        vm.mockCall(
            MARKET_FACTORY_V5, abi.encodeWithSignature("isValidMarket(address)", address(market)), abi.encode(true)
        );
        uint256 mBefore = IERC20Bal(PT_MPENDLE).balanceOf(REFLECTOR);
        assertGt(mBefore, 0);
        address attackerSwap = makeAddr("attackerPendleSwap");

        // 1) aggregator route (KYBERSWAP, needScale) into an attacker-chosen pendleSwap
        TokenInput memory inp = _tokenInput(PT_MPENDLE, address(sy), attackerSwap, 1);
        vm.expectRevert(bytes("INVALID_TOKEN_IN"));
        IPendleReflector(REFLECTOR).reflect(_swapExactTokenForPt(address(market), inp));

        // 2) no swap, but tokenIn (PT) differs from tokenMintSy
        inp = _tokenInput(PT_MPENDLE, address(sy), address(0), 0);
        vm.expectRevert(bytes("INVALID_TOKEN_IN"));
        IPendleReflector(REFLECTOR).reflect(_swapExactTokenForPt(address(market), inp));

        // 3) no swap, tokenIn == tokenMintSy == PT, but the SY does not take the PT
        inp = _tokenInput(PT_MPENDLE, PT_MPENDLE, address(0), 0);
        vm.expectRevert(bytes("INVALID_TOKEN_IN"));
        IPendleReflector(REFLECTOR).reflect(_swapExactTokenForPt(address(market), inp));

        assertEq(IERC20Bal(PT_MPENDLE).balanceOf(REFLECTOR), mBefore, "PT-mPendle stays in Reflector");
        assertEq(IERC20Bal(PT_MPENDLE).allowance(REFLECTOR, PENDLE_ROUTER), 0, "Router never approved for the PT");
    }

    /// Token-input path, registered market, a token its SY takes directly: still scaled to
    /// Reflector's balance, approved and forwarded.
    function test_patched_tokenPathStillReflectsSyInput() public {
        _applyPatch();
        TestSY underlying = new TestSY{salt: bytes32(uint256(7))}(); // stands in for an SY input token
        TestSY sy = new TestSY{salt: bytes32(uint256(8))}();
        TestMarket market = new TestMarket{salt: bytes32(uint256(9))}(address(sy));
        sy.setValidTokenIn(address(underlying));
        underlying.mint(REFLECTOR, 77e18);
        vm.mockCall(
            MARKET_FACTORY_V5, abi.encodeWithSignature("isValidMarket(address)", address(market)), abi.encode(true)
        );

        TokenInput memory inp = _tokenInput(address(underlying), address(underlying), address(0), 0);
        bytes memory input = _swapExactTokenForPt(address(market), inp);
        inp.netTokenIn = 77e18;
        bytes memory forwarded = _swapExactTokenForPt(address(market), inp);

        vm.mockCall(PENDLE_ROUTER, forwarded, abi.encode(uint256(5e18), uint256(0), uint256(0)));
        vm.expectCall(PENDLE_ROUTER, forwarded);
        bytes memory result = IPendleReflector(REFLECTOR).reflect(input);

        (uint256 netPtOut,,) = abi.decode(result, (uint256, uint256, uint256));
        assertEq(netPtOut, 5e18, "Router result is returned");
        assertEq(underlying.allowance(REFLECTOR, PENDLE_ROUTER), type(uint256).max, "Router approved for the input");
    }

    struct SwapData {
        uint8 swapType;
        address extRouter;
        bytes extCalldata;
        bool needScale;
    }

    struct TokenInput {
        address tokenIn;
        uint256 netTokenIn;
        address tokenMintSy;
        address pendleSwap;
        SwapData swapData;
    }

    bytes4 constant SWAP_EXACT_TOKEN_FOR_PT = bytes4(keccak256("swapExactTokenForPt(address,address,uint256,(uint256,uint256,uint256,uint256,uint256),(address,uint256,address,address,(uint8,address,bytes,bool)),(address,uint256,((uint256,uint256,uint256,uint8,address,address,address,address,uint256,uint256,uint256,bytes),bytes,uint256)[],((uint256,uint256,uint256,uint8,address,address,address,address,uint256,uint256,uint256,bytes),bytes,uint256)[],bytes))"));

    function _tokenInput(address tokenIn, address tokenMintSy, address pendleSwap, uint8 swapType)
        internal
        pure
        returns (TokenInput memory inp)
    {
        inp.tokenIn = tokenIn;
        inp.tokenMintSy = tokenMintSy;
        inp.pendleSwap = pendleSwap;
        inp.swapData.swapType = swapType;
        inp.swapData.extRouter = pendleSwap;
        inp.swapData.needScale = swapType != 0;
    }

    function _swapExactTokenForPt(address market, TokenInput memory inp) internal returns (bytes memory) {
        ApproxParams memory guess;
        LimitOrderData memory limit;
        return abi.encodePacked(
            SWAP_EXACT_TOKEN_FOR_PT, abi.encode(makeAddr("receiver"), market, uint256(0), guess, inp, limit)
        );
    }
}
