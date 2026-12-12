// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {Attacker} from "./Yapeswap_exp.sol";

// Patch verification for the Yapeswap (Oct 2026) zero-quorum capture + fake Yearn registry.
//
// The fix (patch/fix.diff): YapePair.updateRegistry() refuses to replace a registry the
// pair already uses ("Yapeswap: REGISTRY LOCKED"). The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/contracts/core/YapePair.sol)
// compiled with the on-chain settings (solc 0.8.6, 999,999 runs; the original recompiles
// byte-for-byte). It is built by crypto-training's scripts/build-poc-patch.mjs and is the
// same code the EVM Playground runs in "Patched" mode. All six pairs run identical code.
//
// Run offline: _shared/run_poc.sh 2026-10-Yapeswap_exp -vv

interface IERC20 {
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
}

interface IYapeFactory {
    function feeToSetter() external view returns (address);
    function registry() external view returns (address);
    function setRegistry(address) external;
}

interface IYapePair {
    function token0() external view returns (address);
    function token1() external view returns (address);
    function getReserves() external view returns (uint112, uint112, uint32);
    function swap(uint256, uint256, address, bytes calldata) external;
    function updateRegistry() external;
    function registry() external view returns (address);
    function farming(address) external view returns (uint256);
}

contract YapeswapPatchTest is Test {
    IYapeFactory constant FACTORY = IYapeFactory(0x46aDc1C052Fafd590F56C42e379d7d16622835a2);
    address constant TIMELOCK = 0x463Ee0E829C8AB20e47A495D47cd8D3C0cA78D8B; // factory.feeToSetter at the fork
    address constant YEARN_REGISTRY = 0x50c1a2eA0a861A967D9d0FFE2AE4012c2E053804; // every pair's registry at the fork
    address constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address constant DAI = 0x6B175474E89094C44Da98b954EedeAC495271d0F;
    address constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address constant USDT = 0xdAC17F958D2ee523a2206206994597C13D831ec7;
    address constant WBTC = 0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599;
    address constant YAPE = 0x757BC268bd50DA88b2d0cf1966652B18e56CA803;

    address[6] PAIRS = [
        0x23c1653E9e13Eefe2e1b5954Bfef00a2DB0483b6, // DAI / USDC
        0x670120d4833633466C7DB4B515c53fa8C5B33B97, // YAPE / WETH
        0x8e5b9D85C8BBd309F571dba0c82DdacAcA897805, // USDC / WETH
        0xE3b43bE5aB96629493F948229EFBEe2c0787Ed25, // WETH / USDT
        0xEC5ED926ed8cFE13dae06Ed5649d0C497F2216B6, // DAI / WETH
        0x0415Af9F90a1F774eDC426047d945b474417c0AA //  WBTC / WETH
    ];

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 26_202_000);
    }

    function _applyPatch() internal {
        for (uint256 i = 0; i < PAIRS.length; i++) {
            string memory file = string.concat("patch/runtime/", vm.toLowercase(vm.toString(PAIRS[i])), ".hex");
            vm.etch(PAIRS[i], vm.parseBytes(vm.trim(vm.readFile(file))));
        }
    }

    function _pairs() internal view returns (address[] memory pairs) {
        pairs = new address[](6);
        for (uint256 i = 0; i < 6; i++) pairs[i] = PAIRS[i];
    }

    function _tokens() internal pure returns (address[] memory tokens) {
        tokens = new address[](6);
        tokens[0] = DAI; tokens[1] = USDC; tokens[2] = USDT; tokens[3] = WETH; tokens[4] = WBTC; tokens[5] = YAPE;
    }

    /// The PoC's governance capture, step for step (same calls, same warps as test/Yapeswap_exp.sol).
    function _captureGovernance() internal returns (Attacker attacker) {
        attacker = new Attacker();
        deal(WETH, address(attacker), 0.001 ether);
        attacker.acquireVotes();
        attacker.propose(1 days, 7 days);
        vm.warp(block.timestamp + 1 days + 1);
        attacker.vote();
        vm.warp(block.timestamp + 7 days + 1);
        attacker.scheduleCall();
        vm.warp(block.timestamp + 1 days + 1);
        attacker.executeCall();
        assertEq(FACTORY.feeToSetter(), address(attacker), "governance capture (unchanged by the patch)");
    }

    /// Sum of the pairs' liquid (non-farmed) token0/token1 balances, per token.
    function _liquid() internal view returns (uint256[6] memory bal) {
        address[] memory tokens = _tokens();
        for (uint256 t = 0; t < tokens.length; t++) {
            for (uint256 i = 0; i < PAIRS.length; i++) {
                IYapePair p = IYapePair(PAIRS[i]);
                if (p.token0() == tokens[t] || p.token1() == tokens[t]) bal[t] += IERC20(tokens[t]).balanceOf(PAIRS[i]);
            }
        }
    }

    /// Control: on the original code the six pairs' liquid reserves end up with the attacker.
    function test_vulnerable_drainsPairReserves() public {
        Attacker attacker = _captureGovernance();
        attacker.capture(_pairs(), _tokens());

        uint256 gotDai = IERC20(DAI).balanceOf(address(attacker));
        uint256 gotUsdc = IERC20(USDC).balanceOf(address(attacker));
        uint256 gotUsdt = IERC20(USDT).balanceOf(address(attacker));
        uint256 gotWeth = IERC20(WETH).balanceOf(address(attacker));
        uint256 gotWbtc = IERC20(WBTC).balanceOf(address(attacker));
        emit log_named_decimal_uint("vulnerable: DAI  stolen", gotDai, 18);
        emit log_named_decimal_uint("vulnerable: USDC stolen", gotUsdc, 6);
        emit log_named_decimal_uint("vulnerable: USDT stolen", gotUsdt, 6);
        emit log_named_decimal_uint("vulnerable: WETH stolen", gotWeth, 18);
        emit log_named_decimal_uint("vulnerable: WBTC stolen", gotWbtc, 8);
        assertGt(gotDai, 100e18, "DAI drained");
        assertGt(gotUsdc, 100e6, "USDC drained");
        assertGt(gotUsdt, 800e6, "USDT drained");
        assertGt(gotWeth, 0.4 ether, "WETH drained");
        assertGt(gotWbtc, 0, "WBTC drained");
        assertEq(IYapePair(PAIRS[0]).registry(), FACTORY.registry(), "pair followed the attacker's registry");
    }

    /// Same attack on the patched pairs: the governance capture still goes through, but the
    /// pairs refuse the attacker's registry, so capture() reverts and no reserve moves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        Attacker attacker = _captureGovernance();

        uint256[6] memory liquidBefore = _liquid();
        uint256 farmedDaiBefore = IYapePair(PAIRS[0]).farming(DAI);

        vm.expectRevert(bytes("Yapeswap: REGISTRY LOCKED"));
        attacker.capture(_pairs(), _tokens());

        uint256[6] memory liquidAfter = _liquid();
        address[] memory tokens = _tokens();
        for (uint256 t = 0; t < tokens.length; t++) {
            assertEq(liquidAfter[t], liquidBefore[t], "pair reserves unchanged");
            if (tokens[t] != YAPE) assertEq(IERC20(tokens[t]).balanceOf(address(attacker)), 0, "attacker got nothing");
        }
        for (uint256 i = 0; i < PAIRS.length; i++) {
            assertEq(IYapePair(PAIRS[i]).registry(), YEARN_REGISTRY, "pairs keep the Yearn registry");
        }
        assertEq(IYapePair(PAIRS[0]).farming(DAI), farmedDaiBefore, "farming books unchanged");
        emit log_named_decimal_uint("patched: DAI  in the six pairs (liquid)", liquidAfter[0], 18);
        emit log_named_decimal_uint("patched: USDT in the six pairs (liquid)", liquidAfter[2], 6);
        emit log_named_decimal_uint("patched: WETH in the six pairs (liquid)", liquidAfter[3], 18);
        emit log_named_decimal_uint("patched: DAI  stolen", IERC20(DAI).balanceOf(address(attacker)), 18);
    }

    /// Even the real feeToSetter (the timelock) can no longer repoint a pair that already has a
    /// registry; a no-op refresh and a pair without a registry still work.
    function test_patched_registryPinnedRefreshAndInitStillWork() public {
        _applyPatch();
        IYapePair pair = IYapePair(PAIRS[0]);

        // 1. refreshing with an unchanged factory registry is a no-op, open to anyone
        vm.prank(makeAddr("anyone"));
        pair.updateRegistry();
        assertEq(pair.registry(), YEARN_REGISTRY);

        // 2. a new factory registry is not picked up by a pair that already has one
        address other = makeAddr("otherRegistry");
        vm.prank(TIMELOCK);
        FACTORY.setRegistry(other);
        vm.expectRevert(bytes("Yapeswap: REGISTRY LOCKED"));
        pair.updateRegistry();
        assertEq(pair.registry(), YEARN_REGISTRY);

        // 3. a pair whose registry was never set (fresh pair) still initialises from the factory
        uint256 slot = _registrySlot(address(pair));
        vm.store(address(pair), bytes32(slot), bytes32(0));
        assertEq(pair.registry(), address(0));
        pair.updateRegistry();
        assertEq(pair.registry(), other, "unset registry is initialised");
    }

    /// Trading through a patched pair is unaffected: an honest WETH -> YAPE swap pays out the
    /// constant-product amount.
    function test_patched_swapStillWorks() public {
        _applyPatch();
        IYapePair pair = IYapePair(PAIRS[1]); // token0 = YAPE, token1 = WETH
        address user = makeAddr("user");
        deal(WETH, user, 0.0005 ether);

        (uint112 r0, uint112 r1,) = pair.getReserves();
        uint256 amountInWithFee = 0.0005 ether * 997;
        uint256 out = (amountInWithFee * r0) / (uint256(r1) * 1000 + amountInWithFee);

        vm.startPrank(user);
        IERC20(WETH).transfer(address(pair), 0.0005 ether);
        pair.swap(out, 0, user, "");
        vm.stopPrank();

        assertEq(IERC20(YAPE).balanceOf(user), out, "user receives the quoted YAPE");
        (uint112 n0, uint112 n1,) = pair.getReserves();
        assertEq(uint256(n0), uint256(r0) - out);
        assertEq(uint256(n1), uint256(r1) + 0.0005 ether);
        emit log_named_decimal_uint("patched: YAPE bought for 0.0005 WETH", out, 18);
    }

    function _registrySlot(address pair) internal view returns (uint256) {
        for (uint256 s = 0; s < 64; s++) {
            if (vm.load(pair, bytes32(s)) == bytes32(uint256(uint160(YEARN_REGISTRY)))) return s;
        }
        revert("registry slot not found");
    }
}
