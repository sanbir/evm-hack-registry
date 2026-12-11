// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

// The PoC's own attack contract (WHALEExploit) and constants, reused unchanged.
import "./WHALE_exp.sol";

// Patch verification for the WHALE hashrate drain (BSC, June 2026).
//
// The fix (patch/fix.diff): WHALE._stagePending() returns before writing the Method-B
// stage when the WHALE transfer comes from the pair itself (`pair.skim(pair)`), so the
// pair can never be recorded as `lastTransfer` and credited hashrate for an LP mint.
// The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/src/WHALE.sol) compiled with the on-chain contract's exact compiler
// settings, immutables carried over; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in
// "Patched" mode.
//
// The fork state (anvil_state.json) already has code at the test contract's first CREATE
// address, so the exploit is deployed with CREATE2 and a fixed salt (EXPLOIT_SALT).
// The state also lacks PancakeFactory's getPair entry, so the functionality test adds
// liquidity the non-Router way WHALE supports (USDT, then WHALE, then pair.mint).
//
// Run offline: _shared/run_poc.sh 2026-06-WHALE_exp --match-path test/WHALE_patch.sol -vv

interface IWHALEPatched {
    function lastTransfer() external view returns (address);
    function settle() external;
    function rawBalanceOf(address account) external view returns (uint256);
}

interface IHashrateView {
    function balanceOf(address account) external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function registeredLp(address user) external view returns (uint256);
    function claim() external;
    function staticAccPerShare() external view returns (uint256);
}

contract WHALEPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xabc79b7c5a0f1fe0ac55fcb7e659d5817e530123.hex";
    uint256 constant FLASH_AMOUNT = 7_772_960_679_833_989_887_601_242;
    bytes32 constant EXPLOIT_SALT = keccak256("WHALE patch test");

    IERC20 constant usdt = IERC20(USDT_TOKEN);
    IERC20 constant whale = IERC20(WHALE_TOKEN);
    IPancakePair constant pair = IPancakePair(WHALE_USDT_PAIR);
    IPancakeRouter constant router = IPancakeRouter(payable(PANCAKE_ROUTER));
    IHashrateView constant hashrate = IHashrateView(WHALE_HASHRATE);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 104_744_230);
        vm.label(ATTACKER, "Attacker EOA");
        vm.label(WHALE_TOKEN, "WHALE");
        vm.label(USDT_TOKEN, "USDT");
        vm.label(WHALE_USDT_PAIR, "WHALE/USDT Pancake pair");
        vm.label(WHALE_HASHRATE, "WHALEHashrate");
        vm.label(POL_VAULT, "PolVault");
        vm.label(PANCAKE_INFINITY_VAULT, "Pancake Infinity Vault");
        vm.label(MOOLAH_PROXY, "Moolah proxy");
    }

    function _applyPatch() internal {
        vm.etch(WHALE_TOKEN, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: on the original WHALE the pair is credited hashrate, harvests the whole
    /// static accumulator into itself, and the attacker swaps it out for USDT.
    function test_vulnerable_exploitDrainsPair() public {
        uint256 pairUsdtBefore = usdt.balanceOf(WHALE_USDT_PAIR);
        uint256 attackerBefore = usdt.balanceOf(ATTACKER);

        vm.startPrank(ATTACKER, ATTACKER);
        WHALEExploit exploit = new WHALEExploit{salt: EXPLOIT_SALT}(ATTACKER);
        exploit.attack(FLASH_AMOUNT);
        vm.stopPrank();

        uint256 profit = usdt.balanceOf(ATTACKER) - attackerBefore;
        emit log_named_decimal_uint("vulnerable: attacker USDT profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: pair hashrate (hWHALE)", hashrate.balanceOf(WHALE_USDT_PAIR), 18);
        emit log_named_decimal_uint(
            "vulnerable: pair USDT lost", pairUsdtBefore - usdt.balanceOf(WHALE_USDT_PAIR), 18
        );
        assertGt(profit, 3400 ether, "vulnerable WHALE should be exploitable");
        assertGt(hashrate.balanceOf(WHALE_USDT_PAIR), 10_000_000 ether, "pair was credited hashrate");
        // The pair's 293,639 WHALE StaticReward (output.txt) equals its hashrate times the
        // WHOLE static accumulator: the pair's reward index was never synced (still 0).
        uint256 backPay = hashrate.balanceOf(WHALE_USDT_PAIR) * hashrate.staticAccPerShare() / 1e18;
        emit log_named_decimal_uint("vulnerable: pair hashrate x staticAccPerShare (WHALE)", backPay, 18);
        assertApproxEqRel(backPay, 293_639_353_231_872_683_566_435, 1e12, "pair paid the whole accumulator");
    }

    /// The patched WHALE: the same attack never credits the pair, the minted WHALE never
    /// appears, the attacker cannot repay its loans and the whole transaction reverts.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 pairUsdtBefore = usdt.balanceOf(WHALE_USDT_PAIR);
        uint256 pairWhaleBefore = IWHALEPatched(WHALE_TOKEN).rawBalanceOf(WHALE_USDT_PAIR);
        uint256 attackerBefore = usdt.balanceOf(ATTACKER);
        uint256 hashrateSupplyBefore = hashrate.totalSupply();

        vm.startPrank(ATTACKER, ATTACKER);
        WHALEExploit exploit = new WHALEExploit{salt: EXPLOIT_SALT}(ATTACKER);
        // The final swap no longer covers both loans: Moolah's pull of the 7,772,960 USDT fails.
        vm.expectRevert(bytes("transferFrom reverted"));
        exploit.attack(FLASH_AMOUNT);
        vm.stopPrank();

        emit log_named_decimal_uint("patched: pair USDT kept", usdt.balanceOf(WHALE_USDT_PAIR), 18);
        emit log_named_decimal_uint("patched: pair hashrate (hWHALE)", hashrate.balanceOf(WHALE_USDT_PAIR), 18);
        assertEq(usdt.balanceOf(WHALE_USDT_PAIR), pairUsdtBefore, "pair USDT not drained");
        assertEq(IWHALEPatched(WHALE_TOKEN).rawBalanceOf(WHALE_USDT_PAIR), pairWhaleBefore, "pair WHALE unchanged");
        assertEq(usdt.balanceOf(ATTACKER), attackerBefore, "attacker gains nothing");
        assertEq(hashrate.balanceOf(WHALE_USDT_PAIR), 0, "pair holds no hashrate");
        assertEq(hashrate.totalSupply(), hashrateSupplyBefore, "no hashrate minted");
    }

    /// Without the loans: skimming WHALE pair -> pair right before an LP mint no longer
    /// makes the pair the credited LP source.
    function test_patched_skimToPairDoesNotStagePair() public {
        _applyPatch();
        address bob = makeAddr("bob");
        deal(USDT_TOKEN, bob, 2_000 ether);
        _buyWhale(bob, 1_000 ether);

        vm.startPrank(bob, bob);
        usdt.transfer(WHALE_USDT_PAIR, 500 ether); // USDT leg first
        whale.transfer(WHALE_USDT_PAIR, whale.balanceOf(bob)); // stages bob
        assertEq(IWHALEPatched(WHALE_TOKEN).lastTransfer(), bob, "bob staged");
        pair.skim(WHALE_USDT_PAIR); // WHALE pair -> pair: the vulnerable code staged the pair here
        assertEq(IWHALEPatched(WHALE_TOKEN).lastTransfer(), bob, "the pair is not staged");
        vm.stopPrank();
        assertEq(hashrate.balanceOf(WHALE_USDT_PAIR), 0, "pair holds no hashrate");
    }

    /// The patched WHALE still stages and credits an honest liquidity add (USDT leg first,
    /// then WHALE, then pair.mint) with LP ledger and hashrate, and that hashrate still
    /// earns mining emission.
    function test_patched_addLiquidityEarnsHashrate() public {
        _applyPatch();
        address alice = makeAddr("alice");
        deal(USDT_TOKEN, alice, 2_000 ether);
        _buyWhale(alice, 500 ether);

        uint256 whaleIn = whale.balanceOf(alice);
        (uint112 r0, uint112 r1,) = pair.getReserves(); // token0 = USDT, token1 = WHALE
        uint256 usdtIn = whaleIn * uint256(r0) / uint256(r1);
        vm.startPrank(alice, alice);
        usdt.transfer(WHALE_USDT_PAIR, usdtIn); // USDT first, as WHALE requires
        whale.transfer(WHALE_USDT_PAIR, whaleIn); // stages alice
        assertEq(IWHALEPatched(WHALE_TOKEN).lastTransfer(), alice, "alice staged");
        pair.mint(alice);
        vm.stopPrank();
        IWHALEPatched(WHALE_TOKEN).settle();

        uint256 lp = pair.balanceOf(alice);
        (uint112 rUsdt,,) = pair.getReserves();
        uint256 expected = 2 * lp * uint256(rUsdt) / pair.totalSupply();
        emit log_named_decimal_uint("patched: alice LP", lp, 18);
        emit log_named_decimal_uint("patched: alice hashrate (hWHALE)", hashrate.balanceOf(alice), 18);
        assertGt(lp, 0, "alice got LP");
        assertEq(hashrate.registeredLp(alice), lp, "LP ledger credited");
        assertApproxEqRel(hashrate.balanceOf(alice), expected, 1e15, "hashrate = 2 x LP-share of the USDT reserve");
        assertEq(IWHALEPatched(WHALE_TOKEN).lastTransfer(), address(0), "stage cleared after settle");

        vm.warp(block.timestamp + 1 days);
        uint256 whaleBefore = IWHALEPatched(WHALE_TOKEN).rawBalanceOf(alice);
        vm.prank(alice);
        hashrate.claim();
        uint256 mined = IWHALEPatched(WHALE_TOKEN).rawBalanceOf(alice) - whaleBefore;
        emit log_named_decimal_uint("patched: alice mined WHALE after 1 day", mined, 18);
        assertGt(mined, 0, "hashrate earns mining emission");
    }

    function _buyWhale(address who, uint256 usdtIn) internal {
        address[] memory path = new address[](2);
        path[0] = USDT_TOKEN;
        path[1] = WHALE_TOKEN;
        vm.startPrank(who, who);
        usdt.approve(PANCAKE_ROUTER, type(uint256).max);
        router.swapExactTokensForTokensSupportingFeeOnTransferTokens(usdtIn, 0, path, who, block.timestamp);
        vm.stopPrank();
    }
}
