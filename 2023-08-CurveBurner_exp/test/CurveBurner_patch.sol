// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {CurveBurnerSandwich} from "./2023-08-CurveBurner.sol";

// Patch verification for the Curve UnderlyingBurner sandwich (August 2023).
//
// UnderlyingBurner.execute() is permissionless and deposited the burner's DAI/USDC/USDT fees into
// the 3pool with add_liquidity(amounts, 0): no minimum mint, so it accepted any rate the
// attacker had arranged in the pool.
//
// The patch (patch/fix.diff) gives that deposit the minimum Curve's replacement burner (the
// "Stable Deposit Burner", 0x1D56495c76d99435d10ecd5b0C3bd6a8EE7cC3bb) uses: the deposit's
// dollar value (DAI 18 decimals, USDC/USDT 6) divided by the 3pool's get_virtual_price(), less
// 0.5%. patch/runtime/<burner>.hex is patch/src/Vyper_contract.vy compiled with the burner's own
// compiler, Vyper 0.2.8 (patch/build-runtime.sh, which also checks that the unpatched verified
// source reproduces the on-chain runtime and that the ABI is unchanged).
//
// The attack contract is the registry's test/2023-08-CurveBurner.sol (CurveBurnerSandwich), a
// copy of the DeFiHackLabs inline attack: Balancer flash loan + Aave v3/v2 + Cream USDT borrows,
// dump USDT into the 3pool, pull DAI/USDC out, call execute(), re-add DAI/USDC, redeem for USDT.
//
// Run offline: _shared/run_poc.sh 2023-08-CurveBurner_exp --match-path test/CurveBurner_patch.sol -vv

interface IUnderlyingBurner {
    function execute() external returns (bool);
    function receiver() external view returns (address);
    function is_killed() external view returns (bool);
}

interface I3Pool {
    function balances(uint256 i) external view returns (uint256);
    function get_virtual_price() external view returns (uint256);
    function calc_token_amount(uint256[3] memory amounts, bool deposit) external view returns (uint256);
}

interface IToken {
    function balanceOf(address) external view returns (uint256);
}

contract CurveBurnerPatchTest is Test {
    IUnderlyingBurner constant BURNER = IUnderlyingBurner(0x786B374B5eef874279f4B7b4de16940e57301A58);
    I3Pool constant POOL = I3Pool(0xbEbc44782C7dB0a1A60Cb6fe97d0b483032FF1C7);
    IToken constant LP = IToken(0x6c3F90f043a72FA612cbac8115EE7e52BDe6E490);
    IToken constant DAI = IToken(0x6B175474E89094C44Da98b954EedeAC495271d0F);
    IToken constant USDC = IToken(0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48);
    IToken constant USDT = IToken(0xdAC17F958D2ee523a2206206994597C13D831ec7);

    string constant PATCHED_RUNTIME = "patch/runtime/0x786b374b5eef874279f4b7b4de16940e57301a58.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 17_823_542);
        vm.label(address(BURNER), "UnderlyingBurner");
        vm.label(address(POOL), "Curve3POOL");
        vm.label(address(LP), "3CRV");
        vm.label(address(DAI), "DAI");
        vm.label(address(USDC), "USDC");
        vm.label(address(USDT), "USDT");
    }

    function _applyPatch() internal {
        vm.etch(address(BURNER), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The deposit's value in 3CRV at the pool's virtual price (no slippage allowance).
    function _fairLp() internal view returns (uint256) {
        uint256 value = DAI.balanceOf(address(BURNER))
            + (USDC.balanceOf(address(BURNER)) + USDT.balanceOf(address(BURNER))) * 1e12;
        return value * 1e18 / POOL.get_virtual_price();
    }

    /// Control: on the original burner the sandwich nets the PoC's 36,700.268952 USDT and the
    /// fee receiver gets far less 3CRV than the burner's fees are worth.
    function test_vulnerable_burnerSandwiched() public {
        address receiver = BURNER.receiver();
        uint256 burnerUsdt = USDT.balanceOf(address(BURNER));
        uint256 fair = _fairLp();
        uint256 lpBefore = LP.balanceOf(receiver);

        CurveBurnerSandwich attacker = new CurveBurnerSandwich();
        attacker.run();

        uint256 profit = USDT.balanceOf(address(attacker));
        uint256 lpReceived = LP.balanceOf(receiver) - lpBefore;
        emit log_named_decimal_uint("vulnerable: burner USDT deposited", burnerUsdt, 6);
        emit log_named_decimal_uint("vulnerable: fair 3CRV for the burner's fees", fair, 18);
        emit log_named_decimal_uint("vulnerable: 3CRV the fee receiver got", lpReceived, 18);
        emit log_named_decimal_uint("vulnerable: attacker USDT profit", profit, 6);
        assertEq(profit, 36_700_268_952, "the PoC's profit");
        assertEq(USDT.balanceOf(address(BURNER)), 0, "burner's USDT went into the pool");
        assertLt(lpReceived, fair * 70 / 100, "receiver got under 70% of the fair 3CRV");
    }

    /// The same attack against the patched burner: execute()'s add_liquidity now demands at least
    /// 99.5% of the fair 3CRV, the manipulated pool mints far less, so the deposit reverts and
    /// takes the whole flash-loan transaction with it.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        address receiver = BURNER.receiver();
        uint256 burnerDai = DAI.balanceOf(address(BURNER));
        uint256 burnerUsdc = USDC.balanceOf(address(BURNER));
        uint256 burnerUsdt = USDT.balanceOf(address(BURNER));
        uint256 lpBefore = LP.balanceOf(receiver);
        uint256[3] memory poolBefore = [POOL.balances(0), POOL.balances(1), POOL.balances(2)];

        CurveBurnerSandwich attacker = new CurveBurnerSandwich();
        vm.expectRevert();
        attacker.run();

        emit log_named_decimal_uint("patched: attacker USDT", USDT.balanceOf(address(attacker)), 6);
        emit log_named_decimal_uint("patched: burner USDT kept", USDT.balanceOf(address(BURNER)), 6);
        assertEq(USDT.balanceOf(address(attacker)), 0, "attacker gains nothing");
        assertEq(DAI.balanceOf(address(BURNER)), burnerDai, "burner keeps its DAI");
        assertEq(USDC.balanceOf(address(BURNER)), burnerUsdc, "burner keeps its USDC");
        assertEq(USDT.balanceOf(address(BURNER)), burnerUsdt, "burner keeps its USDT");
        assertEq(LP.balanceOf(receiver), lpBefore, "no 3CRV minted at the bad rate");
        for (uint256 i; i < 3; ++i) {
            assertEq(POOL.balances(i), poolBefore[i], "3pool balances unchanged");
        }
    }

    /// The guard itself: with the pool in the state the attacker built (USDT-heavy, DAI/USDC
    /// starved), the burner's fees would mint far below the new minimum, the 3pool's
    /// `mint_amount >= min_mint_amount` check fails, and execute() on the patched burner reverts.
    /// (Vyper 0.2.8 does not forward the callee's revert data, so execute() reverts empty; the
    /// 3pool's own "Slippage screwed you" is shown by making the same call as the burner.)
    function test_patched_executeRevertsInManipulatedPool() public {
        _applyPatch();
        Imbalancer imb = new Imbalancer();
        deal(address(USDT), address(imb), 155_744_911 * 1e6);
        imb.imbalance();
        emit log_named_uint("patched: pool DAI after imbalancing", POOL.balances(0) / 1e18);
        emit log_named_uint("patched: pool USDC after imbalancing", POOL.balances(1) / 1e6);
        emit log_named_uint("patched: pool USDT after imbalancing", POOL.balances(2) / 1e6);

        uint256[3] memory amounts =
            [DAI.balanceOf(address(BURNER)), USDC.balanceOf(address(BURNER)), USDT.balanceOf(address(BURNER))];
        uint256 minMint = _fairLp() * 9950 / 10000; // what the patched execute() passes

        uint256 snap = vm.snapshotState();
        vm.prank(address(BURNER));
        I3PoolActions(address(POOL)).add_liquidity(amounts, 0); // the original call
        uint256 minted = LP.balanceOf(address(BURNER));
        vm.revertToState(snap);
        emit log_named_decimal_uint("patched: minimum 3CRV execute() now demands", minMint, 18);
        emit log_named_decimal_uint("patched: 3CRV the manipulated pool would mint", minted, 18);
        assertLt(minted, minMint, "the sandwiched deposit is below the minimum");
        // A floor from calc_token_amount (the write-up's Remediation item 1) reads the same
        // manipulated balances and would let this deposit through.
        uint256 calcFloor = POOL.calc_token_amount(amounts, true) * 995 / 1000;
        emit log_named_decimal_uint("patched: calc_token_amount * 99.5% in that pool", calcFloor, 18);
        assertLe(calcFloor, minted, "a calc_token_amount floor would not block the sandwich");

        vm.prank(address(BURNER));
        vm.expectRevert(bytes("Slippage screwed you"));
        I3PoolActions(address(POOL)).add_liquidity(amounts, minMint);

        vm.expectRevert(bytes(""));
        BURNER.execute();
        assertEq(USDT.balanceOf(address(BURNER)), amounts[2], "burner keeps its USDT");
    }

    /// An honest keeper calling execute() in the real pool: the patched burner deposits all its
    /// fees and forwards exactly the same 3CRV to the fee receiver as the original burner.
    function test_patched_honestExecuteForwardsFees() public {
        address receiver = BURNER.receiver();
        address keeper = makeAddr("keeper");
        uint256 fair = _fairLp();

        uint256 snap = vm.snapshotState();
        uint256 lp0 = LP.balanceOf(receiver);
        vm.prank(keeper);
        BURNER.execute();
        uint256 vulnLp = LP.balanceOf(receiver) - lp0;
        vm.revertToState(snap);

        _applyPatch();
        lp0 = LP.balanceOf(receiver);
        vm.prank(keeper);
        assertTrue(BURNER.execute());
        uint256 patchedLp = LP.balanceOf(receiver) - lp0;

        emit log_named_decimal_uint("patched: fair 3CRV for the burner's fees", fair, 18);
        emit log_named_decimal_uint("patched: 3CRV forwarded to the fee receiver", patchedLp, 18);
        assertEq(patchedLp, vulnLp, "same 3CRV as the original burner");
        assertGe(patchedLp, fair * 9950 / 10000, "within the 0.5% allowance");
        assertEq(DAI.balanceOf(address(BURNER)), 0, "DAI deposited");
        assertEq(USDC.balanceOf(address(BURNER)), 0, "USDC deposited");
        assertEq(USDT.balanceOf(address(BURNER)), 0, "USDT deposited");
        assertEq(LP.balanceOf(address(BURNER)), 0, "3CRV forwarded");
    }
}

interface I3PoolActions {
    function add_liquidity(uint256[3] memory amounts, uint256 min_mint_amount) external;
    function remove_liquidity_imbalance(uint256[3] memory amounts, uint256 max_burn_amount) external;
}

interface IUSDT {
    function approve(address, uint256) external;
}

/// Steps 1-2 of the attack with USDT from deal(): dump USDT into the 3pool, then pull out
/// 97.8% of its DAI and USDC.
contract Imbalancer {
    I3PoolActions constant POOL = I3PoolActions(0xbEbc44782C7dB0a1A60Cb6fe97d0b483032FF1C7);
    IToken constant LP = IToken(0x6c3F90f043a72FA612cbac8115EE7e52BDe6E490);
    IToken constant DAI = IToken(0x6B175474E89094C44Da98b954EedeAC495271d0F);
    IToken constant USDC = IToken(0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48);
    IToken constant USDT = IToken(0xdAC17F958D2ee523a2206206994597C13D831ec7);

    function imbalance() external {
        IUSDT(address(USDT)).approve(address(POOL), type(uint256).max);
        POOL.add_liquidity([uint256(0), 0, USDT.balanceOf(address(this))], 1);
        POOL.remove_liquidity_imbalance(
            [DAI.balanceOf(address(POOL)) * 978 / 1000, USDC.balanceOf(address(POOL)) * 978 / 1000, 0],
            LP.balanceOf(address(this))
        );
    }
}
