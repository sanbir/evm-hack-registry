// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {TTSwapMarketExploit} from "./2026-04-TTSwapMarket.sol";

// Patch verification for the TTSwap Market (Apr 2026) fake-good drain.
//
// The fix (patch/fix.diff): initGood() carries the market's existing `onlyMarketor`
// modifier, so only an address with the market-manager role in the TTS token contract can
// list a new good. The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/src/TTSwap_Market.sol) compiled with the on-chain implementation's exact
// compiler settings (0.8.29, viaIR), immutables carried over; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode. It is etched over the implementation behind the market proxy.
//
// The attack is the Playground's TTSwapMarketExploit (test/2026-04-TTSwapMarket.sol), which
// replays the historical attack initcode with create().
//
// Run offline: _shared/run_poc.sh 2026-04-TTSwapMarket_exp --match-path test/TTSwapMarket_patch.sol -vv

interface IERC20Like {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

interface ITTSwapToken {
    function userConfig(address) external view returns (uint256);
}

interface ITTSwapMarket {
    function initGood(
        address _valuegood,
        uint256 _initial,
        address _erc20address,
        uint256 _goodConfig,
        bytes calldata _normaldata,
        bytes calldata _valuedata,
        address _trader,
        bytes calldata signature
    ) external payable returns (bool);

    function buyGood(
        address _goodid1,
        address _goodid2,
        uint256 _swapQuantity,
        address _recipient,
        bytes calldata data,
        address _trader,
        bytes calldata signature
    ) external payable returns (uint256 good1change, uint256 good2change);
}

/// A plain ERC20 a market manager may list (real balances, standard transferFrom).
contract ListedToken {
    string public name = "Listed";
    string public symbol = "LST";
    uint8 public decimals = 18;
    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
        totalSupply += amount;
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

contract TTSwapMarketPatchTest is Test {
    address constant ATTACKER = 0x12494E12A20267c52c445765e9c204CDa7e7A02e;
    address constant MARKET = 0x5C70a413fcb7ea8c8D478D06F31f8963cE4EE635; // proxy
    address constant MARKET_IMPL = 0x97904142f8d4DFA3e54011cF5Dc19DbcAF5Dd6a6;
    address constant TTS = 0xE9D469b641bDCC9967AC19aefC038710d98F0B5d; // TTS token proxy (role registry)
    address constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address constant USDT = 0xdAC17F958D2ee523a2206206994597C13D831ec7;
    address constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address constant WBTC = 0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599;
    address constant NATIVE = address(1); // TTSwap's native ETH good

    uint256 constant FORK_BLOCK = 24_991_800;
    uint256 constant USERCONFIG_SLOT = 11; // TTSwap_Token: mapping(address => uint256) userConfig
    uint256 constant MARKET_MANAGER_BIT = 1 << 251; // L_UserConfig.isMarketManager
    string constant PATCHED_RUNTIME = "patch/runtime/0x97904142f8d4dfa3e54011cf5dc19dbcaf5dd6a6.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", FORK_BLOCK);
        vm.label(MARKET, "TTSwap Market proxy");
        vm.label(MARKET_IMPL, "TTSwap Market impl");
        vm.label(TTS, "TTS token");
    }

    function _applyPatch() internal {
        vm.etch(MARKET_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    struct Balances {
        uint256 usdt;
        uint256 usdc;
        uint256 wbtc;
        uint256 weth;
        uint256 eth;
    }

    function _marketBalances() internal view returns (Balances memory b) {
        b.usdt = IERC20Like(USDT).balanceOf(MARKET);
        b.usdc = IERC20Like(USDC).balanceOf(MARKET);
        b.wbtc = IERC20Like(WBTC).balanceOf(MARKET);
        b.weth = IERC20Like(WETH).balanceOf(MARKET);
        b.eth = MARKET.balance;
    }

    function _deployExploit() internal returns (TTSwapMarketExploit exploit) {
        // CREATE2 with a fixed salt: avoids any CreateCollision with the fork state.
        exploit = new TTSwapMarketExploit{salt: bytes32("ttswap-patch")}(ATTACKER);
    }

    /// Control: on the original implementation the same attack drains the market.
    function test_vulnerable_marketDrained() public {
        Balances memory before = _marketBalances();
        uint256 attackerBefore = ATTACKER.balance;
        TTSwapMarketExploit exploit = _deployExploit();

        vm.prank(ATTACKER);
        exploit.attack();

        Balances memory afterB = _marketBalances();
        uint256 profit = ATTACKER.balance - attackerBefore;
        emit log_named_decimal_uint("vulnerable: attacker ETH profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: market USDT before", before.usdt, 6);
        emit log_named_decimal_uint("vulnerable: market USDT after", afterB.usdt, 6);
        emit log_named_decimal_uint("vulnerable: market USDC before", before.usdc, 6);
        emit log_named_decimal_uint("vulnerable: market USDC after", afterB.usdc, 6);
        emit log_named_decimal_uint("vulnerable: market WBTC before", before.wbtc, 8);
        emit log_named_decimal_uint("vulnerable: market WBTC after", afterB.wbtc, 8);
        assertEq(profit, 5_098_626_217_469_779_632, "historical profit");
        assertLt(afterB.usdt, before.usdt, "USDT drained");
        assertLt(afterB.usdc, before.usdc, "USDC drained");
    }

    /// The patched implementation: initGood rejects the attacker, the whole attack reverts
    /// and the market keeps every token.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        Balances memory before = _marketBalances();
        uint256 attackerBefore = ATTACKER.balance;
        TTSwapMarketExploit exploit = _deployExploit();

        vm.prank(ATTACKER);
        vm.expectRevert(bytes("CREATE failed"));
        exploit.attack();

        Balances memory afterB = _marketBalances();
        emit log_named_decimal_uint("patched: market USDT after", afterB.usdt, 6);
        emit log_named_decimal_uint("patched: market USDC after", afterB.usdc, 6);
        emit log_named_decimal_uint("patched: market WBTC after", afterB.wbtc, 8);
        emit log_named_decimal_uint("patched: market WETH after", afterB.weth, 18);
        emit log_named_decimal_uint("patched: market ETH after", afterB.eth, 18);
        assertEq(ATTACKER.balance, attackerBefore, "attacker gains nothing");
        assertEq(afterB.usdt, before.usdt, "USDT kept");
        assertEq(afterB.usdc, before.usdc, "USDC kept");
        assertEq(afterB.wbtc, before.wbtc, "WBTC kept");
        assertEq(afterB.weth, before.weth, "WETH kept");
        assertEq(afterB.eth, before.eth, "ETH kept");
    }

    /// The listing step itself: a caller without the market-manager role gets TTSwapError(2).
    function test_patched_initGoodRejectsNonManager() public {
        _applyPatch();
        address lister = makeAddr("lister");
        ListedToken token = new ListedToken();
        token.mint(lister, 1_000_000e18);
        deal(WETH, lister, 1 ether);

        vm.startPrank(lister);
        token.approve(MARKET, type(uint256).max);
        IERC20Like(WETH).approve(MARKET, type(uint256).max);
        vm.expectRevert(abi.encodeWithSignature("TTSwapError(uint256)", 2));
        ITTSwapMarket(MARKET).initGood(WETH, (uint256(1_000_000e18) << 128) | 1 ether, address(token), 0, "", "", lister, "");
        vm.stopPrank();
    }

    /// The patched market still lists goods for a market manager, and honest swaps work:
    /// the manager lists a real token against WETH, then a user buys it with WETH and
    /// sells WETH for USDT from the existing pool.
    function test_patched_managerListsAndUsersTrade() public {
        _applyPatch();
        address manager = makeAddr("manager");
        address user = makeAddr("user");
        // Grant the market-manager role in the TTS token's userConfig mapping (slot 11).
        bytes32 slot = keccak256(abi.encode(manager, USERCONFIG_SLOT));
        vm.store(TTS, slot, bytes32(uint256(vm.load(TTS, slot)) | MARKET_MANAGER_BIT));
        assertTrue(ITTSwapToken(TTS).userConfig(manager) & MARKET_MANAGER_BIT != 0, "manager role set");

        ListedToken token = new ListedToken();
        token.mint(manager, 1_000_000e18);
        deal(WETH, manager, 1 ether);
        vm.startPrank(manager);
        token.approve(MARKET, type(uint256).max);
        IERC20Like(WETH).approve(MARKET, type(uint256).max);
        assertTrue(
            ITTSwapMarket(MARKET).initGood(
                WETH, (uint256(1_000_000e18) << 128) | 1 ether, address(token), 0, "", "", manager, ""
            )
        );
        vm.stopPrank();
        assertEq(token.balanceOf(MARKET), 1_000_000e18, "listed tokens deposited");

        deal(WETH, user, 1 ether);
        vm.startPrank(user);
        IERC20Like(WETH).approve(MARKET, type(uint256).max);
        (, uint256 got) = ITTSwapMarket(MARKET).buyGood(WETH, address(token), 0.01 ether << 128, user, "", user, "");
        uint256 lstOut = got & type(uint128).max;
        uint256 usdtBefore = IERC20Like(USDT).balanceOf(user);
        ITTSwapMarket(MARKET).buyGood(WETH, USDT, 0.01 ether << 128, user, "", user, "");
        vm.stopPrank();
        uint256 usdtOut = IERC20Like(USDT).balanceOf(user) - usdtBefore;

        emit log_named_decimal_uint("patched: user LST for 0.01 WETH", lstOut, 18);
        emit log_named_decimal_uint("patched: user USDT for 0.01 WETH", usdtOut, 6);
        assertEq(token.balanceOf(user), lstOut, "user received the listed token");
        assertGt(lstOut, 0, "bought the new good");
        assertGt(usdtOut, 0, "bought USDT");
        assertEq(IERC20Like(WETH).balanceOf(user), 0.98 ether, "paid 0.02 WETH");
    }
}
