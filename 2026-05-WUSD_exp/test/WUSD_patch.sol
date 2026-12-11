// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
// The EVM Playground's exploit (same Wrapper helpers, same Morpho flash loan, same
// 80-farm / 101-pump / dump sequence as test/WUSD_exp.sol), reused unchanged.
import {WUSDExploit, Wrapper, IWUSD, IGlove, IERC20Min} from "./2026-05-WUSD.sol";

// Patch verification for the WUSD (May 2026) Sybil GLOVE farm.
//
// The fix (patch/fix.diff): WUSD._snap() records the block of the last wrap
// (`_lastSnapBlock`, a new slot appended after the last state variable) and advances the
// global vesting epoch only on the first wrap of a block, so at most once per block.
// Volume wrapped inside one transaction can no longer move the vesting clock it is itself
// measured against. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/contracts/WUSD.sol)
// compiled with the on-chain contract's exact compiler settings, immutables carried
// over; it is built by crypto-training's scripts/build-poc-patch.mjs and is the same
// code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-05-WUSD_exp --match-path test/WUSD_patch.sol --disable-block-gas-limit -vv
// (the attack uses ~71-74M gas, above the forked block's 60M gas limit)

interface ISnapshot {
    function snapshot() external view returns (uint32 epoch, uint112 last, uint112 cumulative);
    function epochOf(address account) external view returns (uint256);
}

interface IGloveCredit {
    function creditOf(address account) external view returns (uint256);
}

contract WUSDPatchTest is Test {
    address constant WUSD_ADDR = 0x068E3563b1c19590F822c0e13445c4FA1b9EEFa5;
    IWUSD constant WUSD = IWUSD(WUSD_ADDR);
    IGlove constant GLOVE = IGlove(0x70c5f366dB60A2a0C59C4C24754803Ee47Ed7284);
    IERC20Min constant USDT = IERC20Min(0xdAC17F958D2ee523a2206206994597C13D831ec7);
    IERC20Min constant USDC = IERC20Min(0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48);
    address constant POOL_USDC = 0xB89F65D6c7d33A35Da7C01934e310a6f40E18A1f;
    address constant POOL_USDT = 0xa2Bd1A142ff49131B8CC70A332bdA0125018c324;

    string constant PATCHED_RUNTIME = "patch/runtime/0x068e3563b1c19590f822c0e13445c4fa1b9eefa5.hex";

    uint256 constant ATTACK_BLOCK = 25_170_426;
    uint256 constant FEE_CAPITAL = 250_000e6; // the PoC's own USDT seed for WUSD's 1% wrap fee

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", ATTACK_BLOCK - 1);
        vm.label(WUSD_ADDR, "WUSD");
        vm.label(address(GLOVE), "GLOVE");
        vm.label(POOL_USDC, "V3_GLO_USDC");
        vm.label(POOL_USDT, "V3_GLO_USDT");
    }

    function _applyPatch() internal {
        bytes memory code = vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME)));
        vm.etch(WUSD_ADDR, code);
    }

    function _epoch() internal view returns (uint256 e) {
        (e,,) = ISnapshot(WUSD_ADDR).snapshot();
    }

    struct Result {
        uint256 gloveFarmed;
        uint256 usdcDrained;
        uint256 usdtDrained;
        uint256 attackerUsdc;
        uint256 epochsAdvanced;
        uint256 gloveSupplyDelta;
    }

    /// The Playground attack, unchanged: seed the fee capital, call run().
    function _attack() internal returns (WUSDExploit exploit, Result memory r) {
        uint256 poolUsdc = USDC.balanceOf(POOL_USDC);
        uint256 poolUsdt = USDT.balanceOf(POOL_USDT);
        uint256 supply = IERC20(address(GLOVE)).totalSupply();
        uint256 epochBefore = _epoch();

        // CREATE2: the fork state already has code at this test contract's first CREATE address.
        exploit = new WUSDExploit{salt: bytes32("wusd-patch")}();
        deal(address(USDT), address(exploit), FEE_CAPITAL);
        exploit.run();

        r.gloveFarmed = exploit.gloveFarmed();
        r.usdcDrained = poolUsdc - USDC.balanceOf(POOL_USDC);
        r.usdtDrained = poolUsdt - USDT.balanceOf(POOL_USDT);
        r.attackerUsdc = USDC.balanceOf(address(exploit));
        r.epochsAdvanced = _epoch() - epochBefore;
        r.gloveSupplyDelta = IERC20(address(GLOVE)).totalSupply() - supply;

        emit log_named_uint("global epochs advanced", r.epochsAdvanced);
        emit log_named_decimal_uint("GLOVE vested and sold", r.gloveFarmed, 18);
        emit log_named_decimal_uint("GLOVE supply change", r.gloveSupplyDelta, 18);
        emit log_named_decimal_uint("USDC drained from GLO/USDC pool", r.usdcDrained, 6);
        emit log_named_decimal_uint("USDT drained from GLO/USDT pool", r.usdtDrained, 6);
        emit log_named_decimal_uint("exploit USDC (Playground profit)", r.attackerUsdc, 6);
    }

    /// Control: on the original WUSD every Sybil vests its 2 GLOVE and the LPs are drained.
    function test_vulnerable_sybilGloveDrainsPools() public {
        (, Result memory r) = _attack();
        assertGe(r.epochsAdvanced, 100, "vulnerable: the pump fast-forwards >=100 epochs");
        assertEq(r.gloveFarmed, 80 * 2e18, "vulnerable: 80 Sybils vest 2 GLOVE each");
        assertGt(r.usdcDrained, 13_000e6, "vulnerable: GLO/USDC pool drained");
        assertGt(r.usdtDrained, 13_000e6, "vulnerable: GLO/USDT pool drained");
        assertEq(r.attackerUsdc, r.usdcDrained, "vulnerable: the drained USDC lands on the exploit");
    }

    /// The patched WUSD: the same attack runs to the end, but nothing vests, the free GLOVE
    /// is burned on unwrap, and neither pool loses a cent.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 poolUsdc = USDC.balanceOf(POOL_USDC);
        uint256 poolUsdt = USDT.balanceOf(POOL_USDT);
        uint256 poolGlo = IERC20(address(GLOVE)).balanceOf(POOL_USDC) + IERC20(address(GLOVE)).balanceOf(POOL_USDT);

        (, Result memory r) = _attack();

        assertLe(r.epochsAdvanced, 1, "patched: the whole attack fits in one block");
        assertEq(r.gloveFarmed, 0, "patched: no Sybil GLOVE vests");
        assertEq(r.gloveSupplyDelta, 0, "patched: every farmed GLOVE is burned again");
        assertEq(r.attackerUsdc, 0, "patched: no USDC profit");
        assertEq(USDC.balanceOf(POOL_USDC), poolUsdc, "patched: GLO/USDC pool keeps its USDC");
        assertEq(USDT.balanceOf(POOL_USDT), poolUsdt, "patched: GLO/USDT pool keeps its USDT");
        assertEq(
            IERC20(address(GLOVE)).balanceOf(POOL_USDC) + IERC20(address(GLOVE)).balanceOf(POOL_USDT),
            poolGlo,
            "patched: no GLOVE sold into the pools"
        );
    }

    /// The patch keeps wrapping and vesting working for a holder: one epoch per block,
    /// a full unwrap after 100 epochs vests the whole 2 GLOVE reward and returns the USDT.
    function test_patched_holderVestsAfter100Blocks() public {
        _applyPatch();
        Wrapper alice = new Wrapper{salt: bytes32("alice")}();
        Wrapper bob = new Wrapper{salt: bytes32("bob")}();
        deal(address(USDT), address(alice), 101_000e6);
        deal(address(USDT), address(bob), 1_000_000e6);

        uint256 e0 = _epoch();
        alice.wrap(100_000e6);
        assertEq(GLOVE.creditlessOf(address(alice)), 2e18, "alice earns 2 creditless GLOVE");
        uint256 start = ISnapshot(WUSD_ADDR).epochOf(address(alice));

        // 600,000 WUSD wrapped in one block (alice + 5 cycles of bob): only the first wrap may advance the clock.
        for (uint256 i; i < 5; ++i) {
            bob.wrap(100_000e6);
            bob.unwrapAll();
        }
        assertLe(_epoch() - e0, 1, "at most one epoch advance per block");

        // Normal volume over later blocks keeps the clock moving: one epoch per block.
        for (uint256 i; i < 101; ++i) {
            vm.roll(block.number + 1);
            bob.wrap(100_000e6);
            bob.unwrapAll();
        }
        assertGe(_epoch() - start, 100, "100 epochs elapsed across 101 blocks");

        alice.unwrapAll();
        assertEq(GLOVE.creditlessOf(address(alice)), 0, "the whole reward vested");
        assertEq(IGloveCredit(address(GLOVE)).creditOf(address(alice)), 2e18, "2 GLOVE are transferable");
        assertEq(USDT.balanceOf(address(alice)), 100_000e6, "principal returned");
        assertEq(WUSD.balanceOf(address(alice)), 0, "WUSD burned");
    }
}

interface IERC20 {
    function totalSupply() external view returns (uint256);
    function balanceOf(address) external view returns (uint256);
}
