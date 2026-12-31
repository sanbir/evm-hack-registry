// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
import {BitCatDrain} from "./2026-12-BitCat.sol";

// Patch verification for the BitCat reward-LP skim (BNB Chain, 2026-12-03).
//
// The fix (patch/fix.diff): the reward loop distributes each unit of reward LP once. A pass (one walk
// over the whole holder list) distributes the reward LP that arrived since the previous pass
// started, each listed holder gets its LP share of that, and a pass never pays out more than it
// distributes. Reward LP that has been put up once is settled and stays in the token. Four values
// are appended after the token's last state variable; nothing else changes.
//
// BitCat is the contract whose code is etched. patch/runtime/<address>.hex is the patched source
// compiled with the on-chain token's exact settings (the original source reproduces the deployed
// bytecode, so the patched runtime differs only by the fix); crypto-training's
// scripts/build-poc-patch.mjs builds it, and it is the same code the EVM Playground runs in
// "Patched" mode. vm.etch replaces only the code, so the token's storage is preserved.
//
// The attack is the Playground exploit (test/2026-12-BitCat.sol), unchanged, called as the replay
// calls it: one phase per block, from the attacker's address. The only difference is that the
// 5,000 zero-amount transfers are sent as 50 calls of 100 in the same block: forge caps a call made
// by the test at the fork's block gas limit (80M), and 5,000 transfers need about 0.5 billion gas.
//
// Run offline: bash ../_shared/run-poc/run_poc.sh 2026-12-BitCat_exp -vv

interface IToken {
    function balanceOf(address) external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function approve(address, uint256) external returns (bool);
}

interface IBitCatView {
    function getLdxUsersize() external view returns (uint256);
}

interface IBitCatRescue {
    function rescueToken(address tokenAddress, uint256 tokens) external payable returns (bool);
}

interface IPancakeRouter {
    function addLiquidity(address, address, uint256, uint256, uint256, uint256, address, uint256)
        external
        returns (uint256, uint256, uint256);
    function swapExactTokensForTokensSupportingFeeOnTransferTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external;
}

address constant ATTACKER = 0x54ef12b5F7ACFf7334afE20324D817686d7268EB;
address constant USDT = 0x55d398326f99059fF775485246999027B3197955;
address constant BITCAT = 0xf01a088dC56006fc7b2bB084092EB7e4b9734Ca7;
address constant PAIR = 0x6116Cb1afb1231C90b722bD2C63e9e99dC3b66e0;
address constant HIGH_FEE_POOL = 0x39dF4Bcd78C2Fc4456F31690Ac13359dE3657dC3;
address constant ROUTER = 0x10ED43C718714eb63d5aA57B78B54704E256024E;
address constant BITCAT_NFT = 0xE2e3E268e5aE3eFDEf9c26d69F1D148a023E5092;

contract BitCat_patch is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xf01a088dc56006fc7b2bb084092eb7e4b9734ca7.hex";

    // BitCat storage slots (forge inspect BitCat storage-layout on the verified source).
    uint256 constant SLOT_LDX_USER = 30; // address[] ldxUser
    uint256 constant SLOT_START_LDX_INDEX = 32; // uint256 startLdxIndex

    struct Outcome {
        uint256 ownLp; // LP the attacker minted for itself
        uint256 rescuedLp; // highFeePool LP that rescueToken moved into the token
        uint256 supplyAtRescue; // LP total supply when it did
        uint256 rewardLp; // reward LP the loop paid the attacker
        uint256 funded; // USDT the attacker put in
        uint256 usdtLeft; // USDT the exploit contract holds at the end
        uint256 gain; // USDT forwarded to the attacker (sell() forwards only a profit)
        uint256 reserveBefore; // reward LP in the token and the highFeePool
        uint256 reserveAfter;
    }

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 137_238_804);
        vm.label(USDT, "USDT");
        vm.label(BITCAT, "BitCat");
        vm.label(PAIR, "BitCat/USDT pair");
        vm.label(HIGH_FEE_POOL, "highFeePool");
        vm.label(ROUTER, "PancakeRouter");
        vm.label(ATTACKER, "Attacker");
    }

    function _applyPatch() internal {
        vm.etch(BITCAT, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _next() internal {
        vm.roll(block.number + 1);
        vm.warp(block.timestamp + 3);
    }

    function _lp(address who) internal view returns (uint256) {
        return IToken(PAIR).balanceOf(who);
    }

    function _reserve() internal view returns (uint256) {
        return _lp(BITCAT) + _lp(HIGH_FEE_POOL);
    }

    // ------------------------------------------------------------------
    // The Playground exploit (test/2026-12-BitCat.sol), unchanged
    // ------------------------------------------------------------------

    function _attack() internal returns (Outcome memory o) {
        o.reserveBefore = _reserve();
        uint256 attackerBefore = IToken(USDT).balanceOf(ATTACKER);

        vm.startPrank(ATTACKER, ATTACKER);
        BitCatDrain x = new BitCatDrain();
        vm.deal(address(x), 1000 ether); // the attacker's own BNB, as in the replay
        x.buy();
        _next();
        x.addLiq();
        _next();
        o.rescuedLp = _lp(HIGH_FEE_POOL);
        o.supplyAtRescue = IToken(PAIR).totalSupply();
        x.rescue();
        _next();
        for (uint256 k = 0; k < 50; k++) {
            x.doTransfers(100);
        }
        _next();
        x.smallBuy();
        _next();
        x.flashBurn();
        _next();
        x.sell();
        vm.stopPrank();

        o.ownLp = x.ownLp();
        o.rewardLp = x.rewardLp();
        o.funded = x.funded();
        o.usdtLeft = IToken(USDT).balanceOf(address(x));
        o.gain = IToken(USDT).balanceOf(ATTACKER) - attackerBefore;
        o.reserveAfter = _reserve();
    }

    /// Control: on the original token the exploit skims most of the reward LP and nets ~3,959 USDT.
    function test_vulnerable_exploitDrainsRewardLp() public {
        Outcome memory o = _attack();

        emit log_named_decimal_uint("vulnerable: reward LP paid to the attacker", o.rewardLp, 18);
        emit log_named_decimal_uint("vulnerable: reward LP reserve before", o.reserveBefore, 18);
        emit log_named_decimal_uint("vulnerable: reward LP reserve after", o.reserveAfter, 18);
        emit log_named_decimal_uint("vulnerable: attacker net USDT", o.gain, 18);

        assertApproxEqAbs(o.gain, 3959.263875339606332962 ether, 0.01 ether, "the replay's profit");
        assertGt(o.rewardLp, 790_000_000 ether, "the loop pays the attacker most of the reserve");
        assertLt(o.reserveAfter, o.reserveBefore / 10, "less than a tenth of the reward LP is left");
    }

    /// Patched token: the same exploit is paid once, its LP share of the LP its own rescueToken call
    /// moved in, and nothing from the reserve that was there before. It ends with less USDT than it put in.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        Outcome memory o = _attack();

        emit log_named_decimal_uint("patched: reward LP paid to the attacker", o.rewardLp, 18);
        emit log_named_decimal_uint("patched: reward LP reserve before", o.reserveBefore, 18);
        emit log_named_decimal_uint("patched: reward LP reserve after", o.reserveAfter, 18);
        emit log_named_decimal_uint("patched: USDT the attacker put in", o.funded, 18);
        emit log_named_decimal_uint("patched: USDT it ends with", o.usdtLeft, 18);
        emit log_named_decimal_uint("patched: attacker net USDT (forwarded profit)", o.gain, 18);

        // No profit: sell() forwards nothing, and the exploit contract holds less than it was funded with.
        assertEq(o.gain, 0, "nothing is forwarded to the attacker");
        assertLt(o.usdtLeft, o.funded, "the attack ends at a loss");
        // The 5,000 forced rounds paid the attacker exactly one LP share of the only new reward LP (the
        // highFeePool LP moved by its own rescueToken call), not a share of the reserve on every visit.
        assertEq(o.rewardLp, o.ownLp * o.rescuedLp / o.supplyAtRescue, "one share of the new LP only");
        // The LP that was in the token before is all still there; of the rescued LP, only the one-off
        // shares of the attacker and of the other listed holders were paid out.
        assertGe(_lp(BITCAT), o.reserveBefore - o.rescuedLp, "the reserve in the token is untouched");
        assertGt(o.reserveAfter, o.reserveBefore * 99 / 100, "the reward LP reserve stays");
    }

    // ------------------------------------------------------------------
    // The patched reward loop still pays honest LP holders, once
    // ------------------------------------------------------------------

    function _ldxUserAt(uint256 i) internal view returns (address) {
        return address(uint160(uint256(vm.load(BITCAT, bytes32(uint256(keccak256(abi.encode(SLOT_LDX_USER))) + i)))));
    }

    // The token's second loop pays NFT holders from the highFeePool. The fix does not touch it, and the
    // offline fork state holds only the part of the NFT-holder list the incident read: an entry it
    // lacks reads as the zero address, which the NFT contract rejects. The tests below therefore
    // switch that loop off by answering the NFT contract's balanceOf with 0 (it then pays nobody).
    function _idleNftLoop() internal {
        vm.mockCall(BITCAT_NFT, abi.encodeWithSignature("balanceOf(address)"), abi.encode(uint256(0)));
    }

    // One round of the reward loop (ten holders): any transfer to the pair runs it, a zero-amount one included.
    function _round(address keeper) internal {
        vm.prank(keeper, keeper);
        IToken(BITCAT).transfer(PAIR, 0);
    }

    // The ten holders the next round visits, in order (the loop's own index arithmetic).
    function _nextTen() internal view returns (address[10] memory users) {
        uint256 size = IBitCatView(BITCAT).getLdxUsersize();
        uint256 idx = uint256(vm.load(BITCAT, bytes32(SLOT_START_LDX_INDEX)));
        for (uint256 i = 0; i < 10; i++) {
            if (idx >= size) idx = 0;
            users[i] = _ldxUserAt(idx);
            idx += 1;
        }
    }

    function _swap(address who, address from, address to, uint256 amount) internal {
        address[] memory path = new address[](2);
        (path[0], path[1]) = (from, to);
        vm.startPrank(who, who);
        IToken(from).approve(ROUTER, type(uint256).max);
        IPancakeRouter(ROUTER).swapExactTokensForTokensSupportingFeeOnTransferTokens(
            amount, 0, path, who, block.timestamp
        );
        vm.stopPrank();
    }

    // Buys BitCat with `buyUsdt` and adds all of it as liquidity, the way a user does it through the router.
    function _addLiquidity(address who, uint256 buyUsdt) internal returns (uint256 minted) {
        _swap(who, USDT, BITCAT, buyUsdt);
        _next();
        vm.startPrank(who, who);
        IToken(BITCAT).approve(ROUTER, type(uint256).max);
        IPancakeRouter(ROUTER).addLiquidity(
            USDT, BITCAT, IToken(USDT).balanceOf(who), IToken(BITCAT).balanceOf(who), 0, 0, who, block.timestamp
        );
        vm.stopPrank();
        _next();
        minted = _lp(who);
    }

    /// The reward LP that was in the token before the change is not paid out again. Reward LP that
    /// arrives afterwards (here: the fee LP a real sell builds) is paid in the next pass over the
    /// list, to every listed holder by its LP share (a holder who joined after the change included),
    /// and running the loop further pays nothing more.
    function test_patched_newRewardLpIsPaidOnceByLpShare() public {
        _applyPatch();
        _idleNftLoop();
        address keeper = makeAddr("keeper");
        address holder = makeAddr("honest LP holder");
        address trader = makeAddr("trader");
        deal(USDT, holder, 400 ether);
        deal(USDT, trader, 50 ether);

        // The trader buys BitCat now and sells it later; the holder buys BitCat and adds liquidity.
        _swap(trader, USDT, BITCAT, 50 ether);
        uint256 minted = _addLiquidity(holder, 200 ether);
        uint256 size = IBitCatView(BITCAT).getLdxUsersize();
        assertEq(_ldxUserAt(size - 1), holder, "the holder is listed");
        assertGt(minted, 0);

        // More than one full pass over the list: the old reserve stays where it is.
        uint256 rounds = size / 10 + 1;
        uint256 pot = _lp(BITCAT);
        for (uint256 r = 0; r < rounds + 1; r++) {
            _round(keeper);
        }
        assertEq(_lp(BITCAT), pot, "the reserve that was already there is not paid out again");
        assertEq(_lp(holder), minted, "and a new holder gets no part of it");
        _next();

        // New reward LP: the trader's sell makes the token build fee LP.
        _swap(trader, BITCAT, USDT, IToken(BITCAT).balanceOf(trader));
        uint256 fresh = _lp(BITCAT) - pot;
        assertGt(fresh, 0, "the sell built new reward LP");
        pot = _lp(BITCAT);
        _next();

        // The rest of the current pass and the whole next one: each holder is paid LP share x new LP.
        uint256 supply = IToken(PAIR).totalSupply();
        uint256[] memory before = new uint256[](size);
        for (uint256 i = 0; i < size; i++) {
            before[i] = _lp(_ldxUserAt(i));
        }
        for (uint256 r = 0; r < 2 * rounds; r++) {
            _round(keeper);
        }
        uint256 paid;
        uint256 paidHolders;
        for (uint256 i = 0; i < size; i++) {
            uint256 expected = before[i] * fresh / supply;
            if (expected < 1e15) expected = 0; // the loop skips payments below 0.001 LP, as before
            assertEq(_lp(_ldxUserAt(i)) - before[i], expected, "holder paid its LP share of the new reward LP");
            if (expected > 0) paidHolders++;
            paid += expected;
        }
        assertEq(_lp(holder) - minted, minted * fresh / supply, "the new holder too");
        assertEq(pot - _lp(BITCAT), paid, "nothing else left the token");
        emit log_named_decimal_uint("patched: new reward LP from one sell", fresh, 18);
        emit log_named_uint("patched: listed holders", size);
        emit log_named_uint("patched: holders paid", paidHolders);
        emit log_named_decimal_uint("patched: reward LP paid to them", paid, 18);
        emit log_named_decimal_uint("patched: of which to the new holder", _lp(holder) - minted, 18);

        // Two more passes: nothing more until more reward LP arrives.
        pot = _lp(BITCAT);
        for (uint256 r = 0; r < 2 * rounds; r++) {
            _round(keeper);
        }
        assertEq(_lp(BITCAT), pot, "paid once");
    }

    /// The limit of the fix. The loop still weighs a holder by the LP it holds when its turn comes, so
    /// one LP position moved from one listed address to the next is counted at each of them. The
    /// patched loop bounds what that can take: a pass never pays out more than the new reward LP it
    /// distributes, so the reserve stays, whatever the number of addresses.
    function test_patched_movingLpBetweenAddressesIsCappedAtNewRewardLp() public {
        _applyPatch();
        _idleNftLoop();
        address whale = makeAddr("whale");
        deal(USDT, whale, 20_000 ether);
        uint256 position = _addLiquidity(whale, 6_000 ether);
        emit log_named_decimal_uint("patched: LP position", position, 18);

        // 35 more addresses of the same owner get listed: each holds 2 LP and makes a small buy.
        address[] memory mine = new address[](36);
        mine[0] = whale;
        for (uint256 i = 1; i < mine.length; i++) {
            mine[i] = makeAddr(string.concat("whale address ", vm.toString(i)));
            vm.prank(whale, whale);
            IToken(PAIR).transfer(mine[i], 2 ether);
            deal(USDT, mine[i], 1 ether);
            _swap(mine[i], USDT, BITCAT, 1 ether);
        }
        uint256 size = IBitCatView(BITCAT).getLdxUsersize();
        assertEq(_ldxUserAt(size - 1), mine[mine.length - 1], "all of them are listed");
        _next();

        // New reward LP: rescueToken moves the highFeePool's LP into the token (anyone may call it for 0.1 BNB).
        uint256 potBefore = _lp(BITCAT);
        uint256 tranche = _lp(HIGH_FEE_POOL);
        uint256 supply = IToken(PAIR).totalSupply();
        uint256 mineBefore;
        for (uint256 i = 0; i < mine.length; i++) {
            mineBefore += _lp(mine[i]);
        }
        vm.deal(whale, 1 ether);
        vm.prank(whale, whale);
        IBitCatRescue(BITCAT).rescueToken{value: 0.1 ether}(USDT, 0);
        assertEq(_lp(BITCAT), potBefore + tranche);
        _next();

        // Three passes over the list. Before each round the whole position is moved to the next of the
        // owner's addresses whose turn it is.
        address at = whale;
        for (uint256 r = 0; r < 3 * (size / 10 + 1); r++) {
            address[10] memory users = _nextTen();
            for (uint256 i = 0; i < 10; i++) {
                if (_isOneOf(users[i], mine)) {
                    if (users[i] != at) {
                        uint256 bal = _lp(at);
                        vm.prank(at, at);
                        IToken(PAIR).transfer(users[i], bal);
                        at = users[i];
                    }
                    break;
                }
            }
            _round(whale);
        }
        uint256 mineAfter;
        for (uint256 i = 0; i < mine.length; i++) {
            mineAfter += _lp(mine[i]);
        }
        uint256 taken = mineAfter - mineBefore;
        emit log_named_decimal_uint("patched: new reward LP (the highFeePool LP)", tranche, 18);
        emit log_named_decimal_uint("patched: the position's LP share of it", mineBefore * tranche / supply, 18);
        emit log_named_decimal_uint("patched: taken by moving it through 36 addresses", taken, 18);
        emit log_named_decimal_uint("patched: reward LP in the token before", potBefore, 18);
        emit log_named_decimal_uint("patched: reward LP in the token after", _lp(BITCAT), 18);

        assertLe(taken, tranche, "never more than the new reward LP");
        assertGe(_lp(BITCAT), potBefore, "the reserve that was there before is untouched");
    }

    function _isOneOf(address a, address[] memory list) internal pure returns (bool) {
        for (uint256 i = 0; i < list.length; i++) {
            if (list[i] == a) return true;
        }
        return false;
    }
}
