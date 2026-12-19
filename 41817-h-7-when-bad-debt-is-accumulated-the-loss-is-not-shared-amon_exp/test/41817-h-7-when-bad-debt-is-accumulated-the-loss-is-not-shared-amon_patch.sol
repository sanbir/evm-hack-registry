// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// Patched Pool: withdrawSimple rebases liquidityIndex to cash / totalShares
// before quoting. PoolFixed and Exploit are unchanged. The control is the
// original test in test/41817-h-7-when-bad-debt-is-accumulated-the-loss-is-not-shared-amon_exp.sol.
import {Exploit, TokenB, Pool} from "../patch/src/test/41817-h-7-when-bad-debt-is-accumulated-the-loss-is-not-shared-amon.sol";

contract Finding41817PatchTest is Test {
    address internal constant SUPPLIER = 0x000000000000000000000000000000000000B0b2;

    /// Same attack, patched pool: withdrawing 50 TB reverts, and the 64 TB stays in the pool.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        TokenB token = e.token();
        Pool pool = e.pool();

        assertEq(token.balanceOf(address(pool)), 64 ether, "setup cash");
        assertEq(pool.aToken(address(token), address(e)), 50 ether, "setup early shares");
        assertEq(pool.aToken(address(token), SUPPLIER), 50 ether, "setup late shares");
        assertEq(pool.liquidityIndex(address(token)), 1e27, "setup index");

        vm.expectRevert(bytes("max"));
        e.run();

        assertEq(token.balanceOf(address(e)), 0, "early supplier received nothing");
        assertEq(token.balanceOf(SUPPLIER), 0, "late supplier received nothing");
        assertEq(token.balanceOf(address(pool)), 64 ether, "pool keeps 64 TB");
        assertEq(pool.aToken(address(token), address(e)), 50 ether, "early shares unchanged");
        assertEq(pool.aToken(address(token), SUPPLIER), 50 ether, "late shares unchanged");
        assertEq(pool.liquidityIndex(address(token)), 1e27, "reverted call rolls the rebase back");
    }

    /// Each 50-share supplier can take 32 TB, and that burn uses the 0.64 index.
    function test_patched_suppliersSplitTheShortfall() public {
        (TokenB token, Pool pool) = _poolWith(64 ether);
        uint256 socialized = 64 ether * 1e27 / 100 ether;

        vm.expectRevert(bytes("max"));
        pool.withdrawSimple(address(token), address(this), 50 ether);
        assertEq(pool.liquidityIndex(address(token)), 1e27, "failed 50 does not stick");
        assertEq(token.balanceOf(address(pool)), 64 ether, "cash unchanged");

        uint256 early = pool.withdrawSimple(address(token), address(this), 32 ether);
        assertEq(early, 32 ether, "early fair share");
        assertEq(pool.liquidityIndex(address(token)), socialized, "index is 0.64");
        assertEq(pool.aToken(address(token), address(this)), 0, "early shares fully burned");
        assertEq(pool.aToken(address(token), SUPPLIER), 50 ether, "late shares still 50");
        assertEq(token.balanceOf(address(this)), 32 ether, "early holds 32");
        assertEq(token.balanceOf(address(pool)), 32 ether, "32 left");

        uint256 late = pool.withdrawSimple(address(token), SUPPLIER, 32 ether);
        assertEq(late, 32 ether, "late fair share");
        assertEq(token.balanceOf(SUPPLIER), 32 ether, "late holds 32");
        assertEq(token.balanceOf(address(pool)), 0, "pool empty");
        assertEq(pool.aToken(address(token), SUPPLIER), 0, "late shares burned");
    }

    /// A pool whose cash covers every share still pays the full balance at index 1.
    function test_patched_fullyBackedWithdrawalPaysInFull() public {
        (TokenB token, Pool pool) = _poolWith(100 ether);

        assertEq(pool.withdrawSimple(address(token), address(this), 50 ether), 50 ether, "early full");
        assertEq(pool.liquidityIndex(address(token)), 1e27, "index stays 1");
        assertEq(pool.withdrawSimple(address(token), SUPPLIER, 50 ether), 50 ether, "late full");
        assertEq(token.balanceOf(address(this)), 50 ether, "early holds 50");
        assertEq(token.balanceOf(SUPPLIER), 50 ether, "late holds 50");
        assertEq(token.balanceOf(address(pool)), 0, "pool empty");
        assertEq(pool.liquidityIndex(address(token)), 1e27, "index still 1");
    }

    function _poolWith(uint256 cash) internal returns (TokenB token, Pool pool) {
        token = new TokenB();
        pool = new Pool(token);
        token.mint(address(pool), cash);
        pool.setIndex(address(token), 1e27);
        pool.setSupply(address(token), address(this), 50 ether);
        pool.setSupply(address(token), SUPPLIER, 50 ether);
    }
}
