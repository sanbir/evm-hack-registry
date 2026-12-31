// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
import {Exploit, LpHolder, IERC20, IPair} from "./2026-12-ATR.sol";

// Patch verification for the ATR LP-dividend double claim (BNB Chain, 2026-12-14).
//
// The fix (patch/fix.diff): ATR.feihong() pays the LP dividend out of the fees collected for it
// instead of minting it. When a round closes, the round's fees (feihongpool) are credited to the
// token's own balance, _balances[address(this)], which acts as the dividend escrow. A claim is
// capped at what the escrow holds and is debited from it. Three added lines in one function; no
// new state variable, so the storage layout is unchanged and the patched code can be etched over
// the live token.
//
// patch/runtime/<address>.hex is the patched source compiled with the on-chain token's exact
// settings (solc 0.6.12, optimizer off; the original source reproduces the deployed bytecode).
// crypto-training's scripts/build-poc-patch.mjs builds it, and it is the same code the EVM
// Playground runs in "Patched" mode.
//
// Run offline: bash ../_shared/run-poc/run_poc.sh 2026-12-ATR_exp -vv

interface IATRViews {
    function get_maxfeihong() external view returns (uint256);
    function getfeihongdetail(uint256 i) external view returns (uint256);
    function getusedbalance(address account) external view returns (uint256); // the raw _balances[account]
}

contract ATR_patch is Test {
    IERC20 constant USDT = IERC20(0x55d398326f99059fF775485246999027B3197955);
    IERC20 constant ATR = IERC20(0x8F5505762ec93e8F2D86BeF8ecdD8fdFe456ac25);
    IATRViews constant ATR_VIEWS = IATRViews(0x8F5505762ec93e8F2D86BeF8ecdD8fdFe456ac25);
    IPair constant PAIR = IPair(0x9698556cE748863659aAA7de16f678EDEA73eDdd); // token0 = USDT, token1 = ATR
    address constant ATTACKER = 0x1111111111111111111111111111111111111111; // Exploit's payee

    string constant PATCHED_RUNTIME = "patch/runtime/0x8f5505762ec93e8f2d86bef8ecdd8fdfe456ac25.hex";

    // ATR storage (verified source, solc 0.6.12): slot 0 = _balances, 11 = feihongpool,
    // 12 = feihongdetail (length).
    uint256 constant SLOT_FEIHONGPOOL = 11;
    uint256 constant SLOT_FEIHONGDETAIL = 12;

    // _balances[address(ATR)], the slot the fix uses as the dividend escrow. The offline fork
    // state only holds the slots the original run touched, so this one would read 0. Its real
    // value at the fork block is 5.55 ATR (eth_getStorageAt at block 139,373,051): ATR that was
    // once sent to the token contract itself. The Playground overlay sets the same value.
    uint256 constant ESCROW_AT_FORK = 5.55 ether;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 139_373_052 - 1);
        vm.label(address(USDT), "USDT");
        vm.label(address(ATR), "ATR");
        vm.label(address(PAIR), "ATR/USDT pair");
        vm.label(ATTACKER, "Attacker");
    }

    function _applyPatch() internal {
        vm.etch(address(ATR), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
        vm.store(address(ATR), keccak256(abi.encode(address(ATR), uint256(0))), bytes32(ESCROW_AT_FORK));
        assertEq(escrow(), ESCROW_AT_FORK, "escrow slot");
    }

    function escrow() internal view returns (uint256) {
        return ATR_VIEWS.getusedbalance(address(ATR));
    }

    function feihongPool() internal view returns (uint256) {
        return uint256(vm.load(address(ATR), bytes32(SLOT_FEIHONGPOOL)));
    }

    function rounds() internal view returns (uint256) {
        return uint256(vm.load(address(ATR), bytes32(SLOT_FEIHONGDETAIL)));
    }

    // ------------------------------------------------------------------
    // The Playground exploit (test/2026-12-ATR.sol), unchanged
    // ------------------------------------------------------------------

    /// Control: on the original code the Playground exploit takes the pair's USDT.
    function test_vulnerable_exploitDrainsPair() public {
        uint256 pairBefore = USDT.balanceOf(address(PAIR));
        uint256 attackerBefore = USDT.balanceOf(ATTACKER);

        // Exploit.run() does both attack rounds in one call. forge halts a call that spends more
        // than the fork block's gas limit (80,000,000), and the two rounds together spend more
        // than that, so gas is not metered for this one call. The Playground gives the same call
        // 3,000,000,000 gas.
        Exploit exploit = new Exploit();
        vm.pauseGasMetering();
        exploit.run();
        vm.resumeGasMetering();

        uint256 gain = USDT.balanceOf(ATTACKER) - attackerBefore;
        emit log_named_decimal_uint("vulnerable: attacker USDT gain", gain, 18);
        emit log_named_decimal_uint("vulnerable: pair USDT before", pairBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair USDT after", USDT.balanceOf(address(PAIR)), 18);
        assertEq(gain, 2939_827032227950434639, "vulnerable: the measured profit");
        assertLt(USDT.balanceOf(address(PAIR)), pairBefore - 2900 ether, "vulnerable: the pair lost the USDT");
    }

    /// Patched code: the same exploit. The first helper is paid the round's real fees, the other
    /// 84 are paid nothing, the flash loan cannot be repaid and the whole attack reverts.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 pairUsdtBefore = USDT.balanceOf(address(PAIR));
        uint256 pairAtrBefore = ATR.balanceOf(address(PAIR));
        uint256 attackerBefore = USDT.balanceOf(ATTACKER);

        Exploit exploit = new Exploit();
        vm.expectRevert(bytes("BEP20: transfer amount exceeds balance"));
        exploit.run();

        emit log_named_decimal_uint("patched: attacker USDT gain", USDT.balanceOf(ATTACKER) - attackerBefore, 18);
        emit log_named_decimal_uint("patched: pair USDT", USDT.balanceOf(address(PAIR)), 18);
        assertEq(USDT.balanceOf(ATTACKER), attackerBefore, "patched: the attacker gains nothing");
        assertEq(USDT.balanceOf(address(PAIR)), pairUsdtBefore, "patched: the pair keeps its USDT");
        assertEq(ATR.balanceOf(address(PAIR)), pairAtrBefore, "patched: the pair keeps its ATR");
    }

    // ------------------------------------------------------------------
    // What the fix does to the re-claim loop, and to an honest LP
    // ------------------------------------------------------------------

    /// One attack round on the patched code, paid with own USDT so nothing has to be repaid: buy
    /// ATR, add liquidity, pass the LP through 85 fresh addresses, sell, remove the liquidity,
    /// sell. The first address is paid exactly what the escrow holds (the fees of the closed
    /// round), every other address is paid 0, and the round trip ends at a loss.
    function test_patched_reclaimLoopIsPaidTheFeesOnce() public {
        _applyPatch();
        (uint256 r0,,) = PAIR.getReserves();
        uint256 buyUsdt = r0 * 4;
        deal(address(USDT), address(this), buyUsdt * 4);
        uint256 usdtBefore = USDT.balanceOf(address(this));

        swapIn(USDT, buyUsdt);
        uint256 pending = feihongPool();
        uint256 roundsBefore = rounds();
        assertGe(pending, ATR_VIEWS.get_maxfeihong(), "the buy's 2% fee fills the dividend pool");

        // Add liquidity. This transfer closes the round and moves its fees into the escrow.
        uint256 atrIn = ATR.balanceOf(address(this)) / 2;
        uint256 cap = ATR_VIEWS.get_maxfeihong() * 50 - 1e18;
        if (atrIn > cap) atrIn = cap;
        ATR.transfer(address(PAIR), atrIn);
        (uint256 u, uint256 a,) = PAIR.getReserves();
        USDT.transfer(address(PAIR), (ATR.balanceOf(address(PAIR)) - a) * u / a);
        uint256 lp = PAIR.mint(address(this));

        assertEq(rounds(), roundsBefore + 1, "one round closed");
        uint256 escrowed = escrow();
        assertEq(escrowed, ESCROW_AT_FORK + pending, "the round's fees are in the escrow");
        uint256 perLp = ATR_VIEWS.getfeihongdetail(rounds() - 1);
        assertGt(perLp * lp, escrowed, "the old formula would mint more than the round collected");

        uint256 first;
        uint256 rest;
        for (uint256 i = 0; i < 85; i++) {
            LpHolder h = new LpHolder();
            PAIR.transfer(address(h), lp);
            uint256 before = ATR.balanceOf(address(this));
            h.claim(ATR, PAIR);
            uint256 got = ATR.balanceOf(address(this)) - before;
            if (i == 0) first = got;
            else rest += got;
        }
        emit log_named_decimal_uint("patched: fees of the closed round (escrow)", escrowed, 18);
        emit log_named_decimal_uint("patched: old formula, per address", perLp * lp, 18);
        emit log_named_decimal_uint("patched: ATR paid to the first address", first, 18);
        emit log_named_decimal_uint("patched: ATR paid to the other 84", rest, 18);
        assertEq(first, escrowed, "the first address is paid the escrow, no more");
        assertEq(rest, 0, "no other address is paid");
        assertEq(escrow(), 0, "the escrow paid it");

        // Step 4 of the attack: sell the ATR, remove the liquidity, sell the ATR that comes back.
        swapIn(ATR, ATR.balanceOf(address(this)));
        PAIR.transfer(address(PAIR), lp);
        PAIR.burn(address(this));
        swapIn(ATR, ATR.balanceOf(address(this)));
        int256 net = int256(USDT.balanceOf(address(this))) - int256(usdtBefore);
        emit log_named_decimal_int("patched: net USDT of the round", net, 18);
        assertLt(net, int256(0), "the round loses USDT, so a flash loan could not be repaid");
    }

    /// An honest LP on the patched code: it adds liquidity, trading fills the dividend pool, and
    /// its next transfer pays it feihongdetail[last] * its LP, the same amount the original code
    /// pays, now taken from the escrow.
    function test_patched_honestLpIsPaidItsDividend() public {
        _applyPatch();
        address lpHolder = makeAddr("honest LP");
        address trader = makeAddr("trader");
        (uint256 r0,,) = PAIR.getReserves();
        deal(address(USDT), lpHolder, 200 ether);
        deal(address(USDT), trader, r0 * 4);

        // The LP buys ATR for 100 USDT and adds it with matching USDT.
        vm.startPrank(lpHolder);
        _swapUsdtFor(lpHolder, 100 ether);
        ATR.transfer(address(PAIR), ATR.balanceOf(lpHolder));
        (uint256 u, uint256 a,) = PAIR.getReserves();
        USDT.transfer(address(PAIR), (ATR.balanceOf(address(PAIR)) - a) * u / a);
        uint256 lp = PAIR.mint(lpHolder);
        vm.stopPrank();
        assertGt(lp, 0, "LP minted");

        // A trader buys; 2% of the ATR leaving the pair goes to the dividend pool.
        vm.startPrank(trader);
        _swapUsdtFor(trader, r0 * 4);
        vm.stopPrank();
        uint256 pending = feihongPool();
        assertGe(pending, ATR_VIEWS.get_maxfeihong(), "the dividend pool is full");

        // The LP's next transfer closes the round and pays its dividend.
        uint256 roundsBefore = rounds();
        uint256 heldBefore = ATR_VIEWS.getusedbalance(lpHolder);
        uint256 lpSupply = PAIR.totalSupply();
        vm.prank(lpHolder);
        ATR.transfer(lpHolder, 0);

        assertEq(rounds(), roundsBefore + 1, "one round closed");
        uint256 perLp = ATR_VIEWS.getfeihongdetail(rounds() - 1);
        assertEq(perLp, pending / lpSupply, "the round pays feihongpool / LP supply per LP");
        uint256 paid = ATR_VIEWS.getusedbalance(lpHolder) - heldBefore;
        emit log_named_decimal_uint("patched: honest LP share of the pair, %", lp * 100 ether / lpSupply, 18);
        emit log_named_decimal_uint("patched: fees of the closed round", pending, 18);
        emit log_named_decimal_uint("patched: dividend paid to the honest LP", paid, 18);
        assertGt(paid, 0, "the LP is paid");
        assertEq(paid, perLp * lp, "the LP is paid feihongdetail[last] * its LP, as before the fix");
        assertEq(escrow(), ESCROW_AT_FORK + pending - paid, "the dividend came out of the escrow");
    }

    // Swaps `amount` of `tokenIn` for the other token directly on the pair; ATR arrives at the pair less its fee.
    function swapIn(IERC20 tokenIn, uint256 amount) internal {
        (uint256 r0, uint256 r1,) = PAIR.getReserves();
        tokenIn.transfer(address(PAIR), amount);
        if (address(tokenIn) == address(USDT)) {
            uint256 inAmt = USDT.balanceOf(address(PAIR)) - r0;
            PAIR.swap(0, inAmt * 9975 * r1 / (r0 * 10000 + inAmt * 9975), address(this), "");
        } else {
            uint256 inAmt = ATR.balanceOf(address(PAIR)) - r1;
            PAIR.swap(inAmt * 9975 * r0 / (r1 * 10000 + inAmt * 9975), 0, address(this), "");
        }
    }

    // Buys ATR with `amount` USDT for `to` (the caller must be pranked as `to`).
    function _swapUsdtFor(address to, uint256 amount) internal {
        (uint256 r0, uint256 r1,) = PAIR.getReserves();
        USDT.transfer(address(PAIR), amount);
        PAIR.swap(0, amount * 9975 * r1 / (r0 * 10000 + amount * 9975), to, "");
    }
}
