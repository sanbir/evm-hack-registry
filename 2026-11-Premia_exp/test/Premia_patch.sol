// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";

// Patch verification for the Premia v3 underwriter vault drain (Arbitrum, 2026-11-01).
//
// The fix (patch/fix.diff): UnderwriterVault keeps an owner-managed `listedPools`
// allowlist (one mapping appended to UnderwriterVaultStorage.Layout, one setter gated by
// the existing `_revertIfNotRegistryOwner`), and `_getQuoteInternal` reverts with the
// existing `Vault__OptionPoolNotListed` unless the factory's pool is on it. A pool anyone
// deployed through the factory is no longer enough for the vault to write collateral.
//
// patch/runtime/<address>.hex is the patched source compiled with the on-chain
// contract's exact compiler settings, immutables carried over. It is built by
// crypto-training's scripts/build-poc-patch.mjs and is the code the EVM Playground runs
// in "Patched" mode. It is etched over the vault implementation that all six vault
// proxies delegate to.
//
// Run offline: _shared/run_poc.sh 2026-11-Premia_exp -vv

interface IERC20 {
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function approve(address, uint256) external returns (bool);
}

interface IOwnable {
    function owner() external view returns (address);
}

struct PoolKey {
    address base;
    address quote;
    address oracleAdapter;
    uint256 strike;
    uint256 maturity;
    bool isCallPool;
}

interface IPoolFactory {
    function getPoolAddress(PoolKey calldata k) external view returns (address pool, bool isDeployed);
}

interface IUnderwriterVault {
    function getQuote(PoolKey calldata poolKey, uint256 size, bool isBuy, address taker)
        external
        view
        returns (uint256 premium);
    function trade(PoolKey calldata poolKey, uint256 size, bool isBuy, uint256 premiumLimit, address referrer)
        external;
    // added by the patch
    function setPoolListed(address pool, bool listed) external;
}

interface IPoolBalances {
    function balanceOf(address account, uint256 id) external view returns (uint256);
}

contract PremiaPatchTest is Test {
    IERC20 internal constant WBTC = IERC20(0x2f2a2543B76A4166549F7aaB2e75Bef0aefC5B0f);
    IERC20 internal constant WETH = IERC20(0x82aF49447D8a07e3bd95BD0d56f35241523fBab1);
    IERC20 internal constant USDCE = IERC20(0xFF970A61A04b1cA14834A43f5dE4533eBDDB5CC8);
    IERC20 internal constant ARB = IERC20(0x912CE59144191C1204E64559FE8253a0e49E6548);

    address internal constant ATTACKER = 0xbeBa8CEfD0D75d747C5AD966Dc17C0Bb60D84dBd;
    address internal constant ATTACK = 0x577168C8c6fA937495C3D6961f1d7D734b2d785f;
    address internal constant WBTC_CALL = 0x45dF5EA836A15B561937Ae8373ab9eE984aea531;
    address internal constant WETH_CALL = 0xbae43c546DFADC69576aE73C68e0694A54F08e1B;
    address internal constant ARB_CALL = 0xDC631d88dbB5eb39f5c4Bf8B4e5298d098912fFf;
    address internal constant WBTC_PUT = 0x6A1FC0E1c60BA6564CDe4910A425F1F1a1d18C1F;
    address internal constant WETH_PUT = 0xD46993F25D298ebbCD31E941156C66f7e628A52a;
    address internal constant ARB_PUT = 0xBe3E229319f86F5EE96EE1Dc0B6D55e8b68a439e;

    // UnderwriterVault implementation behind all six vault proxies (the vulnerable code).
    address internal constant VAULT_IMPL = 0xb539fF8563974D407Fd6d717ff2f930e99093d21;
    // Constructor immutables of the implementation.
    address internal constant VAULT_REGISTRY = 0xBB7456a7661f46ebA8C638cb8CC2Ac181f45F3b9;
    address internal constant FACTORY = 0xAE4fB6622F25f397587F11638dA8CE88C27b5645;
    address internal constant ORACLE_ADAPTER = 0x68BDA63662b16550e86Ad16160625eb293AC3d5F;
    address internal constant BALANCER = 0xBA12222222228d8Ba445958a75a0704d566BF2C8;
    string internal constant PATCHED_RUNTIME = "patch/runtime/0xb539ff8563974d407fd6d717ff2f930e99093d21.hex";

    // Calldata of the three incident transactions (same as test/Premia_exp.sol).
    bytes internal constant SETUP = hex"64a7cece";
    bytes internal constant DRAIN1 =
        hex"bcea0a12000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000030000000000000000000000000000000000000000000000000000000000000000";
    bytes internal constant DRAIN2 =
        hex"bcea0a12000000000000000000000000000000000000000000000000000000000000000300000000000000000000000000000000000000000000000000000000000000060000000000000000000000000000000000000000000000000000000000000001";

    bytes4 internal constant OPTION_POOL_NOT_LISTED = bytes4(keccak256("Vault__OptionPoolNotListed()"));

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8547", 520_166_284);
        vm.label(VAULT_IMPL, "UnderwriterVault");
        vm.label(WBTC_CALL, "WBTC call vault");
        vm.label(ATTACK, "Attack contract");
    }

    function _applyPatch() internal {
        vm.etch(VAULT_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _balances() internal view returns (uint256[6] memory b) {
        b[0] = WBTC.balanceOf(WBTC_CALL);
        b[1] = WETH.balanceOf(WETH_CALL);
        b[2] = ARB.balanceOf(ARB_CALL);
        b[3] = USDCE.balanceOf(WBTC_PUT);
        b[4] = USDCE.balanceOf(WETH_PUT);
        b[5] = USDCE.balanceOf(ARB_PUT);
    }

    function _setup() internal {
        vm.roll(520_166_285);
        vm.warp(1_793_502_877);
        vm.prank(ATTACKER, ATTACKER);
        (bool ok,) = ATTACK.call{value: 0.01 ether, gas: 80_000_000}(SETUP);
        require(ok, "setup");
    }

    function _drain(bytes memory data, uint256 blockNumber, uint256 timestamp)
        internal
        returns (bool ok, bytes memory ret)
    {
        vm.roll(blockNumber);
        vm.warp(timestamp);
        vm.prank(ATTACKER, ATTACKER);
        (ok, ret) = ATTACK.call{gas: 120_000_000}(data);
    }

    function _wbtcCallKey() internal pure returns (PoolKey memory) {
        // The WBTC call pool the setup transaction deploys and the first drain buys from.
        return PoolKey(address(WBTC), address(USDCE), ORACLE_ADAPTER, 78_000e18, 1_793_952_000, true);
    }

    /// Control: the original vault code is drained by the same three calls.
    function test_vulnerable_vaultsDrained() public {
        uint256[6] memory b0 = _balances();
        uint256 attackerBefore = ATTACKER.balance;
        _setup();
        (bool ok1,) = _drain(DRAIN1, 520_166_479, 1_793_502_939);
        (bool ok2,) = _drain(DRAIN2, 520_166_483, 1_793_502_940);
        assertTrue(ok1 && ok2, "both drains succeed on the original code");
        uint256[6] memory b1 = _balances();

        emit log_named_decimal_uint("vulnerable: WBTC call vault lost", b0[0] - b1[0], 8);
        emit log_named_decimal_uint("vulnerable: WETH call vault lost", b0[1] - b1[1], 18);
        emit log_named_decimal_uint("vulnerable: WBTC put vault lost (USDC.e)", b0[3] - b1[3], 6);
        emit log_named_decimal_uint("vulnerable: attacker ETH delta", ATTACKER.balance - attackerBefore, 18);
        assertGt(b0[0] - b1[0], 3.6e8, "WBTC call vault drained");
        assertGt(b0[1] - b1[1], 43e18, "WETH call vault drained");
        assertGt(ATTACKER.balance, attackerBefore + 190 ether, "attacker profits");
    }

    /// Same three calls against the patched vault: both drains revert at the pool check.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256[6] memory b0 = _balances();
        uint256 attackerBefore = ATTACKER.balance;

        _setup(); // the factory still lets anyone deploy the six pools

        vm.roll(520_166_479);
        vm.warp(1_793_502_939);
        vm.prank(ATTACKER, ATTACKER);
        vm.expectRevert(OPTION_POOL_NOT_LISTED);
        (bool ok1,) = ATTACK.call{gas: 120_000_000}(DRAIN1);
        assertTrue(ok1, "expectRevert consumed the drain1 revert");

        vm.roll(520_166_483);
        vm.warp(1_793_502_940);
        vm.prank(ATTACKER, ATTACKER);
        vm.expectRevert(OPTION_POOL_NOT_LISTED);
        (bool ok2,) = ATTACK.call{gas: 120_000_000}(DRAIN2);
        assertTrue(ok2, "expectRevert consumed the drain2 revert");

        uint256[6] memory b1 = _balances();
        for (uint256 i; i < 6; ++i) {
            assertEq(b1[i], b0[i], "vault collateral unchanged");
        }
        emit log_named_decimal_uint("patched: WBTC call vault balance", b1[0], 8);
        emit log_named_decimal_uint("patched: WETH call vault balance", b1[1], 18);
        emit log_named_decimal_uint("patched: WBTC put vault balance (USDC.e)", b1[3], 6);
        emit log_named_decimal_uint("patched: attacker ETH spent", attackerBefore - ATTACKER.balance, 18);
        assertLe(ATTACKER.balance, attackerBefore, "attacker gains nothing");
    }

    /// The vault still sells options: once the registry owner lists the pool, an honest buyer
    /// trades through it, the vault writes collateral into it and the buyer receives the longs.
    /// Delisting turns the same trade off again; only the registry owner can list.
    function test_patched_listedPoolStillTrades() public {
        _applyPatch();
        _setup(); // deploys the WBTC 78,000 call pool used below
        vm.roll(520_166_479);
        vm.warp(1_793_502_939);

        PoolKey memory key = _wbtcCallKey();
        (address pool, bool deployed) = IPoolFactory(FACTORY).getPoolAddress(key);
        assertTrue(deployed, "pool deployed");

        address buyer = makeAddr("buyer");
        vm.prank(BALANCER);
        WBTC.transfer(buyer, 0.05e8);
        vm.prank(buyer);
        WBTC.approve(WBTC_CALL, type(uint256).max);

        uint256 size = 0.1e18; // 0.1 contracts
        IUnderwriterVault vault = IUnderwriterVault(WBTC_CALL);

        // Not listed yet: the honest buyer is refused like the attacker.
        vm.prank(buyer);
        vm.expectRevert(OPTION_POOL_NOT_LISTED);
        vault.trade(key, size, true, type(uint256).max, address(0));

        // Only the registry owner can list.
        vm.prank(buyer);
        vm.expectRevert(bytes4(keccak256("Vault__NotAuthorized()")));
        vault.setPoolListed(pool, true);

        vm.prank(IOwnable(VAULT_REGISTRY).owner());
        vault.setPoolListed(pool, true);

        uint256 quote = vault.getQuote(key, size, true, buyer);
        uint256 vaultBefore = WBTC.balanceOf(WBTC_CALL);
        uint256 poolBefore = WBTC.balanceOf(pool);
        uint256 buyerBefore = WBTC.balanceOf(buyer);

        vm.prank(buyer);
        vault.trade(key, size, true, quote, address(0));

        uint256 longs = IPoolBalances(pool).balanceOf(buyer, 1); // PoolStorage.LONG
        emit log_named_decimal_uint("listed: buyer paid (WBTC)", buyerBefore - WBTC.balanceOf(buyer), 8);
        emit log_named_decimal_uint("listed: collateral written into the pool (WBTC)", WBTC.balanceOf(pool) - poolBefore, 8);
        emit log_named_decimal_uint("listed: buyer longs", longs, 18);
        assertEq(longs, size, "buyer holds the longs");
        assertEq(buyerBefore - WBTC.balanceOf(buyer), quote, "buyer paid the quoted premium");
        assertGe(WBTC.balanceOf(pool) - poolBefore, 0.1e8, "0.1 WBTC collateral written into the pool");
        assertLt(WBTC.balanceOf(WBTC_CALL), vaultBefore + quote, "vault posted the collateral");

        // Delisting stops further writes into the pool.
        vm.prank(IOwnable(VAULT_REGISTRY).owner());
        vault.setPoolListed(pool, false);
        vm.prank(buyer);
        vm.expectRevert(OPTION_POOL_NOT_LISTED);
        vault.trade(key, size, true, type(uint256).max, address(0));
    }
}
