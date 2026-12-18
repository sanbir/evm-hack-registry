// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {GemPadExploitToken} from "./GemPadLock_exp.sol";

// Patch verification for the GemPadLock collectFees -> multipleLock reentrancy (Dec 2024).
//
// The fix (patch/fix.diff) is the reentrancy guard GemPad shipped in its post-hack
// implementation (0x5d5c5d58…): a `_status` slot appended after the last state variable,
// a `nonReentrant` modifier, and `nonReentrant` on collectFees, multipleLock,
// multipleVestingLock, lockLpV3, unlock, editLock, increase/decreaseLiquidityCurrentRange,
// editLockDescription and editProjectTokenMetaData. The patched runtime in
// patch/runtime/<address>.hex is the patched source compiled with the on-chain contract's
// exact compiler settings (0.8.22, via-IR, 200 runs, paris); it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode. The GemPad proxy delegatecalls into that implementation address.
//
// Run: _shared/run_poc.sh 2024-12-GemPadLock_exp -vv

interface IERC20Like {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function transfer(address, uint256) external returns (bool);
}

interface IWETH9 {
    function deposit() external payable;
    function approve(address, uint256) external returns (bool);
    function balanceOf(address) external view returns (uint256);
}

interface IGempadLockView {
    function multipleLock(
        address[] calldata owners,
        address token,
        bool isLpToken,
        uint256[] calldata amounts,
        uint40 unlockDate,
        string memory description,
        string memory metaData,
        address projectToken,
        address referrer
    ) external payable returns (uint256[] memory);

    function lockLpV3(
        address owner,
        address nftManager,
        uint256 nftId,
        uint40 unlockDate,
        string memory description,
        string memory metaData,
        address projectToken,
        address referrer
    ) external payable returns (uint256 id);

    function unlock(uint256 lockId) external;
    function collectFees(uint256 lockId) external returns (uint256 amount0, uint256 amount1);
    function getTotalLockCount() external view returns (uint256);
}

interface INPM {
    struct MintParams {
        address token0;
        address token1;
        uint24 fee;
        int24 tickLower;
        int24 tickUpper;
        uint256 amount0Desired;
        uint256 amount1Desired;
        uint256 amount0Min;
        uint256 amount1Min;
        address recipient;
        uint256 deadline;
    }

    function createAndInitializePoolIfNecessary(address token0, address token1, uint24 fee, uint160 sqrtPriceX96)
        external
        payable
        returns (address pool);

    function mint(MintParams calldata params)
        external
        payable
        returns (uint256 tokenId, uint128 liquidity, uint256 amount0, uint256 amount1);

    function approve(address to, uint256 tokenId) external;
    function ownerOf(uint256 tokenId) external view returns (address);
}

interface ISwapRouter02Like {
    struct ExactInputSingleParams {
        address tokenIn;
        address tokenOut;
        uint24 fee;
        address recipient;
        uint256 amountIn;
        uint256 amountOutMinimum;
        uint160 sqrtPriceLimitX96;
    }

    function exactInputSingle(ExactInputSingleParams calldata params) external payable returns (uint256 amountOut);
}

/// A plain ERC20 with no hooks: the token an honest project would lock.
contract PlainToken {
    string public name = "Plain";
    string public symbol = "PLN";
    uint8 public decimals = 18;
    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    constructor(address to, uint256 amount) {
        balanceOf[to] = amount;
        totalSupply = amount;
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

    function transferFrom(address f, address to, uint256 a) external returns (bool) {
        allowance[f][msg.sender] -= a;
        balanceOf[f] -= a;
        balanceOf[to] += a;
        return true;
    }
}

contract GemPadLockPatchTest is Test {
    address constant GEMPAD = 0x10B5F02956d242aB770605D59B7D27E51E45774C; // proxy
    address constant IMPL = 0xC25c516eB7d86b5EC38c07182f4A2F73aC81eead; // pre-fix GempadLock implementation
    address constant FOMO_WETH_PAIR = 0xc284B5E7222bb225162Ded69Bad6b1C000DE32E8;
    address constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    INPM constant NPM = INPM(0xC36442b4a4522E871399CD717aBDD847Ab11FE88);
    ISwapRouter02Like constant ROUTER = ISwapRouter02Like(0x68b3465833fb72A70ecDF485E0e4C7bD8665Fc45);
    IGempadLockView constant LOCK = IGempadLockView(GEMPAD);
    uint256 constant SEED = 12 ether;
    string constant PATCHED_RUNTIME = "patch/runtime/0xc25c516eb7d86b5ec38c07182f4a2f73ac81eead.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 21_420_584);
        vm.label(GEMPAD, "GempadLock proxy");
        vm.label(IMPL, "GempadLock impl");
        vm.label(FOMO_WETH_PAIR, "FOMO-WETH UniV2");
    }

    function _applyPatch() internal {
        vm.etch(IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _lpOnGempad() internal view returns (uint256) {
        return IERC20Like(FOMO_WETH_PAIR).balanceOf(GEMPAD);
    }

    /// Control: on the original implementation the same exploit mints free locks over
    /// GemPad's FOMO-WETH LP and turns the 12 ETH seed into ~56 ETH.
    function test_vulnerable_freeLocksDrainLockedLp() public {
        uint256 lpBefore = _lpOnGempad();
        GemPadExploitToken exp = new GemPadExploitToken{value: SEED}();
        uint256 held = address(exp).balance; // the seed (+ any dust already at that address)
        uint256 me = address(this).balance;
        exp.exploit_it();
        uint256 locks = exp.multipleLockCount();
        vm.warp(block.timestamp + 1);
        exp.unlock();
        uint256 got = address(this).balance - me;
        emit log_named_uint("vulnerable: free lockIds minted", locks);
        emit log_named_decimal_uint("vulnerable: GemPad FOMO-WETH LP before", lpBefore, 18);
        emit log_named_decimal_uint("vulnerable: GemPad FOMO-WETH LP after", _lpOnGempad(), 18);
        emit log_named_decimal_uint("vulnerable: ETH the exploit held before the attack", held, 18);
        emit log_named_decimal_uint("vulnerable: ETH returned to attacker", got, 18);
        assertGt(locks, 0, "reentrancy should mint free locks");
        assertGt(got, held + 40 ether, "attacker should profit > 40 ETH");
        assertLt(_lpOnGempad(), lpBefore, "GemPad should lose locked LP");
    }

    /// Patched: the re-entrant multipleLock hits the guard, collectFees reverts and with it
    /// the whole exploit; no lock is created and GemPad keeps every LP token.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 lpBefore = _lpOnGempad();
        uint256 lockCountBefore = LOCK.getTotalLockCount();
        GemPadExploitToken exp = new GemPadExploitToken{value: SEED}();
        uint256 held = address(exp).balance; // the seed (+ any dust already at that address)
        uint256 me = address(this).balance;

        // The guard's ReentrancyGuardReentrantCall makes the fee token's transfer fail,
        // which the UniV3 pool reports as "TF"; NPM.collect and collectFees bubble it up.
        vm.expectRevert(bytes("TF"));
        exp.exploit_it();

        assertEq(exp.multipleLockCount(), 0, "no free lock minted");
        assertEq(LOCK.getTotalLockCount(), lockCountBefore, "no lock created at all");
        assertEq(_lpOnGempad(), lpBefore, "GemPad keeps all locked LP");

        vm.warp(block.timestamp + 1);
        exp.unlock(); // nothing to unlock: only the seed comes back
        uint256 got = address(this).balance - me;
        emit log_named_decimal_uint("patched: GemPad FOMO-WETH LP before", lpBefore, 18);
        emit log_named_decimal_uint("patched: GemPad FOMO-WETH LP after", _lpOnGempad(), 18);
        emit log_named_decimal_uint("patched: ETH returned to attacker", got, 18);
        emit log_named_decimal_uint("patched: ETH the exploit held before the attack", held, 18);
        assertLe(got, held, "attacker gets back at most what the exploit held");
    }

    /// The patch keeps normal locking working: multipleLock then unlock returns the tokens.
    function test_patched_multipleLockAndUnlockStillWork() public {
        _applyPatch();
        address alice = makeAddr("alice");
        PlainToken token = new PlainToken(alice, 1_000 ether);

        address[] memory owners = new address[](2);
        owners[0] = alice;
        owners[1] = alice;
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 100 ether;
        amounts[1] = 50 ether;
        uint40 unlockDate = uint40(block.timestamp + 1 days);

        vm.startPrank(alice);
        token.approve(GEMPAD, type(uint256).max);
        uint256[] memory ids = LOCK.multipleLock(
            owners, address(token), false, amounts, unlockDate, "team", "", address(token), address(0)
        );
        assertEq(token.balanceOf(GEMPAD), 150 ether, "GemPad holds the locked tokens");

        vm.expectRevert(); // still locked
        LOCK.unlock(ids[0]);

        vm.warp(unlockDate);
        LOCK.unlock(ids[0]);
        LOCK.unlock(ids[1]); // the guard was released after the previous call
        vm.stopPrank();
        assertEq(token.balanceOf(alice), 1_000 ether, "alice got every locked token back");
        assertEq(token.balanceOf(GEMPAD), 0);
    }

    /// The patch keeps V3 fee collection working for an honest lock: collectFees pays the
    /// accrued fees of both tokens to the lock owner.
    function test_patched_collectFeesStillWorks() public {
        _applyPatch();
        address alice = makeAddr("alice");
        PlainToken token = new PlainToken(alice, 1_000_000 ether);
        vm.deal(alice, 200 ether);

        vm.startPrank(alice);
        IWETH9(WETH).deposit{value: 200 ether}();
        (address t0, address t1) = address(token) < WETH ? (address(token), WETH) : (WETH, address(token));
        NPM.createAndInitializePoolIfNecessary(t0, t1, 500, uint160(1 << 96)); // price 1:1
        token.approve(address(NPM), type(uint256).max);
        IWETH9(WETH).approve(address(NPM), type(uint256).max);
        (uint256 nftId,,,) = NPM.mint(
            INPM.MintParams({
                token0: t0,
                token1: t1,
                fee: 500,
                tickLower: -1000,
                tickUpper: 1000,
                amount0Desired: 100 ether,
                amount1Desired: 100 ether,
                amount0Min: 0,
                amount1Min: 0,
                recipient: alice,
                deadline: block.timestamp
            })
        );
        NPM.approve(GEMPAD, nftId);
        uint256 lockId =
            LOCK.lockLpV3(alice, address(NPM), nftId, uint40(block.timestamp + 30 days), "", "", address(token), address(0));
        assertEq(NPM.ownerOf(nftId), GEMPAD, "NFT locked");

        // Trade both ways so the position earns fees in both tokens.
        token.approve(address(ROUTER), type(uint256).max);
        IWETH9(WETH).approve(address(ROUTER), type(uint256).max);
        ROUTER.exactInputSingle(
            ISwapRouter02Like.ExactInputSingleParams(address(token), WETH, 500, alice, 10 ether, 0, 0)
        );
        ROUTER.exactInputSingle(
            ISwapRouter02Like.ExactInputSingleParams(WETH, address(token), 500, alice, 10 ether, 0, 0)
        );

        uint256 tokBefore = token.balanceOf(alice);
        uint256 wethBefore = IWETH9(WETH).balanceOf(alice);
        (uint256 a0, uint256 a1) = LOCK.collectFees(lockId);
        vm.stopPrank();

        (uint256 feeTok, uint256 feeWeth) = t0 == address(token) ? (a0, a1) : (a1, a0);
        emit log_named_decimal_uint("patched: collected token fees", feeTok, 18);
        emit log_named_decimal_uint("patched: collected WETH fees", feeWeth, 18);
        // 0.05% of each 10-token trade, minus rounding.
        assertApproxEqAbs(feeTok, 0.005 ether, 1e6, "token fee");
        assertApproxEqAbs(feeWeth, 0.005 ether, 1e6, "WETH fee");
        assertEq(token.balanceOf(alice) - tokBefore, feeTok, "owner received token fees");
        assertEq(IWETH9(WETH).balanceOf(alice) - wethBefore, feeWeth, "owner received WETH fees");
        assertEq(NPM.ownerOf(nftId), GEMPAD, "NFT stays locked");
    }

    receive() external payable {}
}
