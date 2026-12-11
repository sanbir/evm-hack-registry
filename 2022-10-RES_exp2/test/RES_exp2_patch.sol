// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {RESExploit} from "./RES_exp2.sol";

// Patch verification for the RES token (BEP20TokenA) pool-reserve burn (BSC, Oct 2022).
//
// The fix (patch/fix.diff): _thisAToB() still sells the token contract's parked fee RES
// through the router, but no longer calls _burn(_swapV2Pair, burnNumber) + sync()
// afterwards. The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/BEP20TokenA.sol) compiled with the on-chain contract's exact compiler
// settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is the same
// code the EVM Playground runs in "Patched" mode.
//
// The attack is test/RES_exp2.sol's RESExploit (the Playground's exploit contract, a
// copy of the DeFiHackLabs inline attack): 30,000 WBNB seed -> USDT, two stacked DODO
// flash loans, buyRES x4, thisAToB(), sellRES, sellALL, repay, forward all USDT to the
// attacker EOA.
//
// Run: _shared/run_poc.sh 2022-10-RES_exp2 -vv

interface IERC20Like {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function totalSupply() external view returns (uint256);
}

interface IRESLike is IERC20Like {
    function thisAToB() external;
}

interface IPairLike {
    function getReserves() external view returns (uint112, uint112, uint32);
}

interface IRouterLike {
    function swapExactTokensForTokensSupportingFeeOnTransferTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external;
}

contract RESExp2PatchTest is Test {
    IRESLike constant RES = IRESLike(0xecCD8B08Ac3B587B7175D40Fb9C60a20990F8D21);
    IERC20Like constant ALL = IERC20Like(0x04C0f31C0f59496cf195d2d7F1dA908152722DE7);
    IERC20Like constant USDT = IERC20Like(0x55d398326f99059fF775485246999027B3197955);
    IRouterLike constant ROUTER = IRouterLike(0x10ED43C718714eb63d5aA57B78B54704E256024E);
    address constant USDT_RES_PAIR = 0x05ba2c512788bd95cd6D61D3109c53a14b01c82A;
    address constant USDT_ALL_PAIR = 0x1B214e38C5e861c56e12a69b6BAA0B45eFe5C8Eb;
    address constant ATTACKER = 0x986b2e2a1cf303536138d8aC762447500Fd781c6; // RESExploit forwards here

    uint256 constant SEED_BNB = 30_000 ether;
    // USDT the 30,000 WBNB seed swaps into at the fork block (USDTBefore in the original PoC).
    uint256 constant SEED_USDT = 7_929_485_047_488_834_098_613_121;
    string constant PATCHED_RUNTIME = "patch/runtime/0xeccd8b08ac3b587b7175d40fb9c60a20990f8d21.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 21_948_016);
        // anvil_state.json stores these EOAs (nonces 311, 1,090,197, 0 and 7) with the one-byte
        // code 0x00, so isContract() is true for them and RES/ALL revert "no white contract" when
        // fees pay them (RES _lpAddress, referral/fee wallets, the original ReceiveToken address).
        // On chain they have no code; clear it. Applies to the control and the patched runs alike.
        vm.etch(0xe3f0C9F99BECced5197300d64ea3a814ECD862f7, ""); // RES _lpAddress
        vm.etch(0xea0A6E3c511bbD10f4519EcE37Dc24887e11b55d, "");
        vm.etch(0x272dC5Ab4Aba4c80DcD5dc46299dB44614d32Edd, "");
        vm.etch(0x3F693Effc53908d517F186A20431f756C90c2229, "");
        vm.label(address(RES), "RES (BEP20TokenA)");
        vm.label(address(ALL), "ALL");
        vm.label(address(USDT), "USDT");
        vm.label(USDT_RES_PAIR, "USDT/RES pair");
        vm.label(USDT_ALL_PAIR, "USDT/ALL pair");
    }

    function _applyPatch() internal {
        vm.etch(address(RES), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _poolUsdt() internal view returns (uint256) {
        return USDT.balanceOf(USDT_RES_PAIR) + USDT.balanceOf(USDT_ALL_PAIR);
    }

    /// Runs the Playground's exploit contract. Returns the USDT the attacker EOA received
    /// (seed included) and the USDT held by the two pairs before/after.
    function _attack() internal returns (uint256 received, uint256 poolsBefore, uint256 poolsAfter) {
        poolsBefore = _poolUsdt();
        uint256 attackerBefore = USDT.balanceOf(ATTACKER);
        RESExploit exploit = new RESExploit();
        vm.deal(address(this), SEED_BNB);
        exploit.run{value: SEED_BNB}();
        received = USDT.balanceOf(ATTACKER) - attackerBefore;
        poolsAfter = _poolUsdt();
    }

    /// Control: on the original RES the same attack ends with ~195,442.92 USDT more than
    /// the seed, taken from the two pairs.
    function test_vulnerable_poolBurnDrainsPairs() public {
        (uint256 received, uint256 poolsBefore, uint256 poolsAfter) = _attack();
        emit log_named_decimal_uint("vulnerable: attacker USDT received", received, 18);
        emit log_named_decimal_uint("vulnerable: attacker profit over seed", received - SEED_USDT, 18);
        emit log_named_decimal_uint("vulnerable: pairs lost USDT", poolsBefore - poolsAfter, 18);
        assertGt(received, SEED_USDT + 195_000 ether, "vulnerable RES should pay out ~195k USDT over the seed");
        assertGt(poolsBefore - poolsAfter, 195_000 ether, "pairs should lose ~195k USDT");
    }

    /// Patched: the same attack runs to the end but returns less than the seed; the pairs
    /// end with more USDT than they started with.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 supplyBefore = RES.totalSupply();
        (uint256 received, uint256 poolsBefore, uint256 poolsAfter) = _attack();
        emit log_named_decimal_uint("patched: attacker USDT received", received, 18);
        emit log_named_decimal_uint("patched: attacker loss vs seed", SEED_USDT - received, 18);
        emit log_named_decimal_uint("patched: pairs USDT before", poolsBefore, 18);
        emit log_named_decimal_uint("patched: pairs USDT after", poolsAfter, 18);
        assertLe(received, SEED_USDT, "attacker must not get more than the seed back");
        assertGe(poolsAfter, poolsBefore, "pairs must not lose USDT");
        assertEq(RES.totalSupply(), supplyBefore, "no RES burned out of the pair");
    }

    /// The patched token still trades and the fee sweep still converts parked RES to ALL:
    /// an honest buy parks fee RES, thisAToB() sells all of it into the pair as a normal
    /// swap (k does not drop, the pair keeps the RES it paid for), and a sell still works.
    function test_patched_buySweepSellStillWork() public {
        _applyPatch();
        address user = makeAddr("user");
        deal(address(USDT), user, 20_000 ether);

        _swap(user, address(USDT), address(RES), 20_000 ether);
        uint256 userRes = RES.balanceOf(user);
        assertGt(userRes, 0, "buy delivered RES");

        uint256 parked = RES.balanceOf(address(RES));
        assertGt(parked, 0, "buy fee parked RES in the token contract");
        (uint256 u0, uint256 r0,) = IPairLike(USDT_RES_PAIR).getReserves(); // token0 = USDT, token1 = RES
        uint256 supplyBefore = RES.totalSupply();
        uint256 allBefore = ALL.balanceOf(address(RES));

        RES.thisAToB();

        (uint256 u1, uint256 r1,) = IPairLike(USDT_RES_PAIR).getReserves();
        emit log_named_decimal_uint("sweep: RES sold into the pair", parked, 8);
        emit log_named_decimal_uint("sweep: USDT paid out by the pair", u0 - u1, 18);
        assertEq(RES.balanceOf(address(RES)), 0, "sweep sold all parked RES");
        assertEq(r1, r0 + parked, "pair keeps the RES it was paid (no burn)");
        assertEq(RES.totalSupply(), supplyBefore, "no RES burned");
        assertLt(u1, u0, "pair paid USDT for the RES");
        assertGe(u1 * r1, u0 * r0, "k does not drop");
        assertGt(ALL.balanceOf(address(RES)), allBefore, "sweep bought ALL");

        uint256 usdtBefore = USDT.balanceOf(user);
        _swap(user, address(RES), address(USDT), userRes / 2);
        assertGt(USDT.balanceOf(user), usdtBefore, "sell paid USDT");
    }

    function _swap(address user, address tokenIn, address tokenOut, uint256 amountIn) internal {
        address[] memory path = new address[](2);
        path[0] = tokenIn;
        path[1] = tokenOut;
        vm.startPrank(user, user);
        IERC20Like(tokenIn).approve(address(ROUTER), type(uint256).max);
        ROUTER.swapExactTokensForTokensSupportingFeeOnTransferTokens(amountIn, 0, path, user, block.timestamp);
        vm.stopPrank();
    }
}
