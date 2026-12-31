// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
import {Exploit} from "./2026-12-MemeNation.sol";

// Patch verification for the MemeNation forced dividend payout (BNB Chain, 2026-12-17).
//
// The fix (patch/fix.diff): before _autoPayout() swaps holders' BNB dividends for the reward
// token, it reads the BNB/reward pool's blockTimestampLast and skips the payout when the pool
// has already traded at the current block timestamp. The dividends stay owed. MemeNation is the
// contract whose code is etched. patch/runtime/<address>.hex is the patched source compiled with
// the on-chain token's exact settings (the original source reproduces the deployed bytecode, so
// the patched runtime differs only by the fix); crypto-training's scripts/build-poc-patch.mjs
// builds it, and it is the same code the EVM Playground runs in "Patched" mode. vm.etch replaces
// only the code, so MemeNation's storage (balances, dividends, payout list) is preserved.
//
// Run offline: bash ../_shared/run-poc/run_poc.sh 2026-12-MemeNation_exp -vv

interface IToken {
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function approve(address, uint256) external returns (bool);
}

interface IRouter {
    function swapExactTokensForTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external returns (uint256[] memory);

    function getAmountOut(uint256 amountIn, uint256 reserveIn, uint256 reserveOut) external pure returns (uint256);
}

interface IPair {
    function getReserves() external view returns (uint112, uint112, uint32);
    function token0() external view returns (address);
}

address constant ATTACKER = 0x1111111111111111111111111111111111111111; // Exploit's payee
address constant MEMEN = 0xeF9a61e7A7c4D2249c740c4c0458c992598c4714;
address constant WBNB = 0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c;
address constant SHIB = 0x2859e4544C4bB03966803b044A93563Bd2D0DD4D;
address constant ROUTER = 0x10ED43C718714eb63d5aA57B78B54704E256024E;
address constant SHIB_POOL = 0x6b7b3523a6660a5fcE3c28E1536CC8dd8D57f7E0; // PancakeSwap V2 SHIB/WBNB
address constant RECIPIENT = 0xeDdCc31d69efaaeb1d0F7763019b1AAE38Eb441C; // the attack's 0-token transfer target

uint256 constant LOAN = 0x47cc85152d8692167; // 82.78 WBNB, the attack's loan
uint256 constant PAYOUT_CALLS = 49; // as in the attack

// The attack's own sequence (buy SHIB, 49 zero transfers, sell SHIB) run on WBNB the contract
// already holds instead of a flash loan, so a losing round trip completes and can be measured
// instead of reverting on the loan repayment.
contract SeededSandwich {
    function run() external {
        IToken(WBNB).approve(ROUTER, type(uint256).max);
        IToken(SHIB).approve(ROUTER, type(uint256).max);
        swap(WBNB, SHIB, IToken(WBNB).balanceOf(address(this)));
        for (uint256 i = 0; i < PAYOUT_CALLS; i++) {
            IToken(MEMEN).transfer(RECIPIENT, 0);
        }
        swap(SHIB, WBNB, IToken(SHIB).balanceOf(address(this)));
    }

    function swap(address from, address to, uint256 amount) internal {
        address[] memory path = new address[](2);
        (path[0], path[1]) = (from, to);
        IRouter(ROUTER).swapExactTokensForTokens(amount, 0, path, address(this), block.timestamp);
    }
}

contract MemeNation_patch is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xef9a61e7a7c4d2249c740c4c0458c992598c4714.hex";
    bytes32 constant TRANSFER_TOPIC = keccak256("Transfer(address,address,uint256)");

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 139_936_775);
        vm.label(MEMEN, "MemeNation");
        vm.label(WBNB, "WBNB");
        vm.label(SHIB, "SHIB");
        vm.label(ROUTER, "PancakeSwap V2 Router");
        vm.label(SHIB_POOL, "SHIB/WBNB pool");
        vm.label(ATTACKER, "Attacker");
    }

    function _applyPatch() internal {
        vm.etch(MEMEN, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: on the original MemeNation the Playground exploit makes the token spend its
    /// holders' dividends at the pumped price and the attacker keeps the difference.
    function test_vulnerable_forcedPayoutsPayTheAttacker() public {
        uint256 memenBnb = MEMEN.balance;
        uint256 attackerWbnb = IToken(WBNB).balanceOf(ATTACKER);

        Exploit exploit = new Exploit();
        exploit.run();

        uint256 spent = memenBnb - MEMEN.balance;
        uint256 profit = IToken(WBNB).balanceOf(ATTACKER) - attackerWbnb;
        emit log_named_decimal_uint("vulnerable: MemeNation BNB spent on SHIB", spent, 18);
        emit log_named_decimal_uint("vulnerable: attacker WBNB profit", profit, 18);
        assertEq(spent, 590_718_323_011_710_338, "dividends spent, as in the attack tx");
        assertEq(profit, 345_491_803_392_314_564, "attacker profit, as in the attack tx");
    }

    /// Patched MemeNation: the same exploit reverts, MemeNation keeps its holders' BNB.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 memenBnb = MEMEN.balance;
        uint256 attackerWbnb = IToken(WBNB).balanceOf(ATTACKER);
        (uint112 r0, uint112 r1,) = IPair(SHIB_POOL).getReserves();

        Exploit exploit = new Exploit();
        // No forced buys, so the SHIB round trip loses to swap fees and Aave cannot pull the
        // loan plus premium back from the exploit contract.
        vm.expectRevert();
        exploit.run();

        (uint112 s0, uint112 s1,) = IPair(SHIB_POOL).getReserves();
        emit log_named_decimal_uint("patched: MemeNation BNB spent on SHIB", memenBnb - MEMEN.balance, 18);
        emit log_named_decimal_uint("patched: attacker WBNB profit", IToken(WBNB).balanceOf(ATTACKER) - attackerWbnb, 18);
        assertEq(MEMEN.balance, memenBnb, "MemeNation keeps its holders' BNB dividends");
        assertEq(IToken(WBNB).balanceOf(ATTACKER), attackerWbnb, "attacker gains nothing");
        assertEq(IToken(WBNB).balanceOf(address(exploit)), 0, "exploit contract holds nothing");
        assertTrue(s0 == r0 && s1 == r1, "SHIB pool untouched");
    }

    /// Patched MemeNation, the same buy / 49 zero transfers / sell with its own capital instead
    /// of a flash loan, so nothing reverts: every forced payout is skipped and the round trip
    /// only pays swap fees.
    function test_patched_forcedPayoutsAreSkipped() public {
        _applyPatch();
        SeededSandwich sandwich = new SeededSandwich();
        deal(WBNB, address(sandwich), LOAN);
        uint256 memenBnb = MEMEN.balance;

        sandwich.run();

        uint256 end = IToken(WBNB).balanceOf(address(sandwich));
        emit log_named_decimal_uint("patched: MemeNation BNB spent on SHIB", memenBnb - MEMEN.balance, 18);
        emit log_named_decimal_uint("patched: WBNB before the round trip", LOAN, 18);
        emit log_named_decimal_uint("patched: WBNB after the round trip", end, 18);
        assertEq(MEMEN.balance, memenBnb, "no dividend BNB is swapped at the pumped price");
        assertLt(end, LOAN, "the round trip loses money");
    }

    /// Patched MemeNation still pays dividends: a transfer while nobody has moved the SHIB pool
    /// in this block runs the payout, at exactly the pool's untouched price. A second transfer
    /// in the same block is skipped (the payout's own swap moved the pool); it resumes later.
    function test_patched_payoutStillWorksAtUntouchedPrice() public {
        _applyPatch();
        address user = makeAddr("user");
        (uint256 reserveShib, uint256 reserveWbnb) = _reserves();
        uint256 memenBnb = MEMEN.balance;

        vm.recordLogs();
        vm.prank(user);
        IToken(MEMEN).transfer(RECIPIENT, 0);

        uint256 spent = memenBnb - MEMEN.balance;
        (uint256 paid, uint256 holders) = _shibPaidOut(vm.getRecordedLogs());
        uint256 quote = IRouter(ROUTER).getAmountOut(spent, reserveWbnb, reserveShib);
        emit log_named_decimal_uint("patched: honest payout, BNB spent", spent, 18);
        emit log_named_decimal_uint("patched: honest payout, SHIB sent to holders", paid, 18);
        emit log_named_uint("patched: honest payout, holders paid", holders);
        assertGt(spent, 0, "the payout swaps the holders' BNB dividends");
        assertGt(holders, 0, "holders receive the reward token");
        // The holders get what the untouched pool quotes for that BNB, minus at most one unit of
        // rounding dust per holder.
        assertLe(paid, quote, "not more than the pool's quote");
        assertGe(paid + 10, quote, "the whole quote reaches the holders");

        // Same block again: the pool has now traded at this timestamp, so the payout waits.
        uint256 afterFirst = MEMEN.balance;
        vm.prank(user);
        IToken(MEMEN).transfer(RECIPIENT, 0);
        assertEq(MEMEN.balance, afterFirst, "second payout in the same block is skipped");

        // Next block: the payout runs again.
        vm.warp(block.timestamp + 3);
        vm.roll(block.number + 1);
        vm.prank(user);
        IToken(MEMEN).transfer(RECIPIENT, 0);
        emit log_named_decimal_uint("patched: next block payout, BNB spent", afterFirst - MEMEN.balance, 18);
        assertLt(MEMEN.balance, afterFirst, "the payout resumes in a later block");
    }

    function _reserves() internal view returns (uint256 reserveShib, uint256 reserveWbnb) {
        (uint112 r0, uint112 r1,) = IPair(SHIB_POOL).getReserves();
        (reserveShib, reserveWbnb) = IPair(SHIB_POOL).token0() == SHIB ? (r0, r1) : (r1, r0);
    }

    /// Sum of the SHIB that MemeNation sent out in the recorded logs, and to how many holders.
    function _shibPaidOut(Vm.Log[] memory logs) internal pure returns (uint256 paid, uint256 holders) {
        for (uint256 i = 0; i < logs.length; i++) {
            Vm.Log memory l = logs[i];
            if (l.emitter != SHIB || l.topics.length != 3 || l.topics[0] != TRANSFER_TOPIC) continue;
            if (address(uint160(uint256(l.topics[1]))) != MEMEN) continue;
            paid += abi.decode(l.data, (uint256));
            holders++;
        }
    }
}
