// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {CurveCrvEthDrain} from "./Curve_exp02.sol";

// Patch verification for the Curve crv/ETH pool drain (July 2023, Vyper 0.3.0 lock bug).
//
// The pool's source asks for one shared lock: add_liquidity, remove_liquidity,
// remove_liquidity_one_coin, exchange, exchange_underlying, claim_admin_fees and
// apply_new_parameters all carry @nonreentrant('lock'). Vyper 0.2.15-0.3.0 gave each of
// those decorators its own storage slot (slots 0-6 here), so one function never saw
// another's lock. Vyper 0.3.1 fixed the compiler (one slot per key), but recompiling
// with it moves every state variable (price_scale 7 -> 1, ...), so that runtime cannot be
// placed over the live pool's storage.
//
// The patch (patch/fix.diff) gives the seven functions the lock the source asked for:
// one `reentrancy_lock` flag, appended after the last state variable (slot 43, zero on
// chain), checked and set on entry and cleared before return. patch/runtime/<pool>.hex is
// patch/src/Vyper_contract.vy compiled with the pool's own compiler, Vyper 0.3.0
// (patch/build-runtime.sh, which also checks that the unpatched source reproduces the
// on-chain runtime). Every original slot keeps its position.
//
// The attack contract is the registry's test/Curve_exp02.sol (CurveCrvEthDrain): a copy of
// the DeFiHackLabs inline attack (10,000 WETH Balancer flash loan, 20 rounds of
// add_liquidity / remove_liquidity / remove_liquidity_one_coin / exchange, re-entering
// add_liquidity + exchange from receive() while remove_liquidity pays out ETH).
//
// Run offline: _shared/run_poc.sh 2023-07-Curve_exp02 --match-path test/Curve_exp02_patch.sol -vv

interface ICurveCryptoPool {
    function add_liquidity(uint256[2] memory amounts, uint256 min_mint_amount, bool use_eth)
        external
        payable
        returns (uint256);
    function remove_liquidity(uint256 token_amount, uint256[2] memory min_amounts, bool use_eth) external;
    function remove_liquidity_one_coin(uint256 token_amount, uint256 i, uint256 min_amount, bool use_eth)
        external
        returns (uint256);
    function exchange(uint256 i, uint256 j, uint256 dx, uint256 min_dy, bool use_eth)
        external
        payable
        returns (uint256);
    function balances(uint256 i) external view returns (uint256);
    function D() external view returns (uint256);
    function get_virtual_price() external view returns (uint256);
}

interface IERC20Like {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

contract CurveExp02PatchTest is Test {
    ICurveCryptoPool constant POOL = ICurveCryptoPool(0x8301AE4fc9c624d1D396cbDAa1ed877821D7C511);
    IERC20Like constant WETH = IERC20Like(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2);
    IERC20Like constant CRV = IERC20Like(0xD533a949740bb3306d119CC777fa900bA034cd52);
    IERC20Like constant LP = IERC20Like(0xEd4064f376cB8d68F770FB1Ff088a3d0F3FF5c4d);

    string constant PATCHED_RUNTIME = "patch/runtime/0x8301ae4fc9c624d1d396cbdaa1ed877821d7c511.hex";
    bytes32 constant LOCK_SLOT = bytes32(uint256(43)); // reentrancy_lock (vyper -f layout)

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 17_807_829);
        vm.label(address(POOL), "CurvePool crv/ETH");
        vm.label(address(WETH), "WETH");
        vm.label(address(CRV), "CRV");
        vm.label(address(LP), "LP");
    }

    function _applyPatch() internal {
        vm.etch(address(POOL), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _poolEth() internal view returns (uint256) {
        return address(POOL).balance;
    }

    /// Control: the unpatched pool is drained by the same attack at the same block.
    function test_vulnerable_poolDrained() public {
        uint256 ethBefore = _poolEth();
        uint256 crvBefore = CRV.balanceOf(address(POOL));
        CurveCrvEthDrain attacker = new CurveCrvEthDrain();
        attacker.run();
        uint256 profit = WETH.balanceOf(address(attacker));
        emit log_named_decimal_uint("vulnerable: attacker WETH profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: pool ETH before", ethBefore, 18);
        emit log_named_decimal_uint("vulnerable: pool ETH after", _poolEth(), 18);
        emit log_named_decimal_uint("vulnerable: pool CRV before", crvBefore, 18);
        emit log_named_decimal_uint("vulnerable: pool CRV after", CRV.balanceOf(address(POOL)), 18);
        assertEq(profit, 7_929_437_137_321_151_670_373, "the PoC's profit");
        assertLt(_poolEth(), ethBefore - 7_000 ether, "pool lost its ETH");
    }

    /// The same attack against the patched pool: the re-entrant add_liquidity() fails the
    /// shared lock, so remove_liquidity()'s ETH payout fails and the whole flash loan reverts.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 ethBefore = _poolEth();
        uint256 crvBefore = CRV.balanceOf(address(POOL));
        uint256 b0 = POOL.balances(0);
        uint256 b1 = POOL.balances(1);
        uint256 dBefore = POOL.D();

        CurveCrvEthDrain attacker = new CurveCrvEthDrain();
        vm.expectRevert();
        attacker.run();

        emit log_named_decimal_uint("patched: attacker WETH", WETH.balanceOf(address(attacker)), 18);
        emit log_named_decimal_uint("patched: pool ETH", _poolEth(), 18);
        emit log_named_decimal_uint("patched: pool CRV", CRV.balanceOf(address(POOL)), 18);
        assertEq(WETH.balanceOf(address(attacker)), 0, "attacker gains nothing");
        assertEq(_poolEth(), ethBefore, "pool keeps its ETH");
        assertEq(CRV.balanceOf(address(POOL)), crvBefore, "pool keeps its CRV");
        assertEq(POOL.balances(0), b0, "balances[0] unchanged");
        assertEq(POOL.balances(1), b1, "balances[1] unchanged");
        assertEq(POOL.D(), dBefore, "D unchanged");
        assertEq(vm.load(address(POOL), LOCK_SLOT), bytes32(0), "lock not left set");
    }

    /// The re-entry itself: a contract that calls add_liquidity() from inside the ETH payout
    /// of remove_liquidity() is refused on the patched pool (and accepted on the vulnerable one).
    function test_patched_crossFunctionReentryRefused() public {
        Reenterer r = new Reenterer();
        vm.deal(address(r), 30 ether);

        uint256 snap = vm.snapshotState();
        r.go(); // vulnerable pool: the nested add_liquidity() succeeds
        assertTrue(r.reentered(), "vulnerable pool accepts the re-entry");
        vm.revertToState(snap);

        _applyPatch();
        vm.expectRevert();
        r.go();
        assertFalse(r.reentered());
    }

    /// An honest LP and trader get exactly the same results from the patched pool as from the
    /// original: add ETH liquidity, swap ETH -> CRV -> ETH, withdraw both ways.
    function test_patched_liquidityAndSwapsUnchanged() public {
        uint256 snap = vm.snapshotState();
        uint256[6] memory vuln = _honestFlow();
        vm.revertToState(snap);

        _applyPatch();
        uint256[6] memory pat = _honestFlow();

        emit log_named_decimal_uint("patched: LP minted for 10 ETH", pat[0], 18);
        emit log_named_decimal_uint("patched: CRV for 1 ETH", pat[1], 18);
        emit log_named_decimal_uint("patched: ETH back for that CRV", pat[2], 18);
        emit log_named_decimal_uint("patched: ETH from remove_liquidity (half)", pat[3], 18);
        emit log_named_decimal_uint("patched: CRV from remove_liquidity (half)", pat[4], 18);
        emit log_named_decimal_uint("patched: ETH from remove_liquidity_one_coin", pat[5], 18);
        for (uint256 k; k < 6; ++k) {
            assertGt(pat[k], 0);
            assertEq(pat[k], vuln[k], "same result as the original pool");
        }
        assertEq(vm.load(address(POOL), LOCK_SLOT), bytes32(0), "lock cleared after every call");
    }

    function _honestFlow() internal returns (uint256[6] memory out) {
        address user = makeAddr("honestLP");
        vm.deal(user, 20 ether);
        vm.startPrank(user);
        CRV.approve(address(POOL), type(uint256).max);

        out[0] = POOL.add_liquidity{value: 10 ether}([uint256(10 ether), 0], 0, true);
        out[1] = POOL.exchange{value: 1 ether}(0, 1, 1 ether, 0, true);
        out[2] = POOL.exchange(1, 0, out[1], 0, true);

        uint256 lp = LP.balanceOf(user);
        uint256 eth0 = user.balance;
        uint256 crv0 = CRV.balanceOf(user);
        POOL.remove_liquidity(lp / 2, [uint256(0), 0], true);
        out[3] = user.balance - eth0;
        out[4] = CRV.balanceOf(user) - crv0;
        out[5] = POOL.remove_liquidity_one_coin(LP.balanceOf(user), 0, 0, true);
        vm.stopPrank();
    }
}

/// Adds 10 ETH of liquidity, then removes it with use_eth = true and, while the pool pays
/// out ETH (before it writes back the CRV balance and D), adds 10 ETH again: the same
/// cross-function re-entry the exploit makes, at a small scale.
contract Reenterer {
    ICurveCryptoPool constant POOL = ICurveCryptoPool(0x8301AE4fc9c624d1D396cbDAa1ed877821D7C511);
    IERC20Like constant LP = IERC20Like(0xEd4064f376cB8d68F770FB1Ff088a3d0F3FF5c4d);
    bool public reentered;
    bool armed;

    function go() external {
        POOL.add_liquidity{value: 10 ether}([uint256(10 ether), 0], 0, true);
        armed = true;
        POOL.remove_liquidity(LP.balanceOf(address(this)), [uint256(0), 0], true);
        armed = false;
    }

    receive() external payable {
        if (msg.sender == address(POOL) && armed) {
            armed = false;
            POOL.add_liquidity{value: 10 ether}([uint256(10 ether), 0], 0, true);
            reentered = true;
        }
    }
}
