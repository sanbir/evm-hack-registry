// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {
    OMNI404Exploit,
    IUniswapV3Pool,
    ATTACKER,
    O404,
    POOL,
    WETH,
    FORK_BLOCK,
    MIN_SQRT_RATIO_PLUS_ONE
} from "./OMNI404Erc404Rounding_exp.sol";

// Patch verification for the OMNI404 (O404) ERC-404 transfer(id <= 50) drain (Sep 2026).
//
// The fix (patch/fix.diff): O404.transfer(to, value) is a pure ERC-20 transfer. It no
// longer reads a value <= maxTotalSupplyERC721 (50) as an ERC-721 id and so never moves
// a whole `units` (1e18) plus an NFT for a 1..50 wei transfer (ERC404 v2 semantics).
// The patched runtime in patch/runtime/<address>.hex is the patched source (patch/src/...)
// compiled with the on-chain contract's exact compiler settings, immutables carried over;
// it is built by crypto-training's scripts/build-poc-patch.mjs and is the same code the
// EVM Playground runs in "Patched" mode.
//
// The attack is the unchanged OMNI404Exploit from test/OMNI404Erc404Rounding_exp.sol.
//
// Run offline: _shared/run_poc.sh 2026-09-OMNI404Erc404Rounding_exp --match-path test/OMNI404Erc404Rounding_patch.sol -vv

interface IO404Full {
    function transfer(address to, uint256 value) external returns (bool);
    function transferFrom(address from, address to, uint256 valueOrId) external returns (bool);
    function balanceOf(address) external view returns (uint256);
    function ownerOf(uint256 id) external view returns (address);
    function erc721BalanceOf(address) external view returns (uint256);
    function minted() external view returns (uint256);
}

/// An honest buyer: exact-output swaps on the UniV3 WETH/O404 pool, paying WETH in the callback.
contract HonestBuyer {
    function buyExact(uint256 amountOut) external {
        IUniswapV3Pool(POOL).swap(address(this), true, -int256(amountOut), MIN_SQRT_RATIO_PLUS_ONE, "");
    }

    function uniswapV3SwapCallback(int256 amount0Delta, int256, bytes calldata) external {
        require(msg.sender == POOL, "not pool");
        if (amount0Delta > 0) IERC20(WETH).transfer(msg.sender, uint256(amount0Delta));
    }

    function send(address to, uint256 value) external {
        IO404Full(O404).transfer(to, value);
    }

    function sendNft(address to, uint256 id) external {
        IO404Full(O404).transferFrom(address(this), to, id);
    }
}

contract OMNI404Erc404RoundingPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xd5c02bb3e40494d4674778306da43a56138a383e.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", FORK_BLOCK);
        vm.label(O404, "OMNI404");
        vm.label(POOL, "UniV3 WETH/O404 1%");
        vm.label(WETH, "WETH");
    }

    function _applyPatch() internal {
        vm.etch(O404, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _newExploit() internal returns (OMNI404Exploit exploit) {
        exploit = new OMNI404Exploit(ATTACKER);
        vm.deal(address(exploit), 0);
    }

    /// Control: the unpatched token lets the attacker drain WETH from the pool (same attack, same block).
    function test_vulnerable_exploitDrainsPool() public {
        uint256 poolWethBefore = IERC20(WETH).balanceOf(POOL);
        OMNI404Exploit exploit = _newExploit();
        vm.prank(ATTACKER);
        exploit.attack();

        uint256 profit = IERC20(WETH).balanceOf(ATTACKER);
        uint256 poolWethAfter = IERC20(WETH).balanceOf(POOL);
        emit log_named_decimal_uint("vulnerable: attacker WETH profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: pool WETH before", poolWethBefore, 18);
        emit log_named_decimal_uint("vulnerable: pool WETH after", poolWethAfter, 18);
        assertGt(profit, 1 ether, "vulnerable pool should be drained");
        assertLt(poolWethAfter, poolWethBefore, "pool WETH should drop");
    }

    /// Patched token: the same attack reverts (it cannot repay its Balancer flash loan) and nothing moves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 poolWethBefore = IERC20(WETH).balanceOf(POOL);
        uint256 poolO404Before = IO404Full(O404).balanceOf(POOL);
        uint256 mintedBefore = IO404Full(O404).minted();
        OMNI404Exploit exploit = _newExploit();

        vm.prank(ATTACKER);
        vm.expectRevert(bytes(""));
        exploit.attack();

        emit log_named_decimal_uint("patched: attacker WETH", IERC20(WETH).balanceOf(ATTACKER), 18);
        emit log_named_decimal_uint("patched: pool WETH after", IERC20(WETH).balanceOf(POOL), 18);
        emit log_named_decimal_uint("patched: pool O404 after", IO404Full(O404).balanceOf(POOL), 18);
        assertEq(IERC20(WETH).balanceOf(ATTACKER), 0, "attacker gets no WETH");
        assertEq(IERC20(WETH).balanceOf(POOL), poolWethBefore, "pool keeps its WETH");
        assertEq(IO404Full(O404).balanceOf(POOL), poolO404Before, "pool keeps its O404");
        assertEq(IO404Full(O404).minted(), mintedBefore, "no NFT minted");
    }

    /// Even with the pool holding NFT ids (the attack's seeding step), a 1 wei payout from the
    /// pool moves exactly 1 wei on the patched token, and the pool keeps the id.
    function test_patched_poolPaysOutExactWei() public {
        _applyPatch();
        HonestBuyer buyer = new HonestBuyer();
        deal(WETH, address(buyer), 1 ether);

        // Put one NFT on the pool the honest way (ERC-721 transferFrom), as the attack's seeding did.
        buyer.buyExact(1.5 ether);
        assertEq(IO404Full(O404).erc721BalanceOf(address(buyer)), 1, "buyer minted one NFT");
        uint256 poolO404 = IO404Full(O404).balanceOf(POOL);
        uint256 id;
        for (uint256 i = 1; i <= IO404Full(O404).minted(); i++) {
            if (IO404Full(O404).ownerOf(i) == address(buyer)) id = i;
        }
        buyer.sendNft(POOL, id);
        assertEq(IO404Full(O404).ownerOf(id), POOL, "pool owns the id");
        assertEq(IO404Full(O404).balanceOf(POOL), poolO404 + 1 ether, "ERC-721 path moves one unit");

        // Exact-output of `id` wei: the pool's transfer(buyer, id) is an ERC-20 transfer of `id` wei.
        uint256 buyerBefore = IO404Full(O404).balanceOf(address(buyer));
        uint256 poolBefore = IO404Full(O404).balanceOf(POOL);
        buyer.buyExact(id);
        emit log_named_uint("patched: exact-output wei requested", id);
        emit log_named_uint("patched: O404 wei received", IO404Full(O404).balanceOf(address(buyer)) - buyerBefore);
        assertEq(IO404Full(O404).balanceOf(address(buyer)) - buyerBefore, id, "buyer gets exactly id wei");
        assertEq(poolBefore - IO404Full(O404).balanceOf(POOL), id, "pool pays exactly id wei");
        assertEq(IO404Full(O404).ownerOf(id), POOL, "the id stays with the pool");
    }

    /// Ordinary ERC-20 and ERC-721 transfers still work on the patched token.
    function test_patched_erc20AndNftTransfersStillWork() public {
        _applyPatch();
        HonestBuyer buyer = new HonestBuyer();
        address alice = makeAddr("alice");
        deal(WETH, address(buyer), 1 ether);

        buyer.buyExact(2.5 ether);
        assertEq(IO404Full(O404).balanceOf(address(buyer)), 2.5 ether, "bought 2.5 O404");
        assertEq(IO404Full(O404).erc721BalanceOf(address(buyer)), 2, "two NFTs minted to the buyer");

        // A small ERC-20 transfer moves exactly that amount and no NFT.
        buyer.send(alice, 5);
        assertEq(IO404Full(O404).balanceOf(alice), 5, "alice gets 5 wei");
        assertEq(IO404Full(O404).erc721BalanceOf(alice), 0, "no NFT for 5 wei");
        assertEq(IO404Full(O404).erc721BalanceOf(address(buyer)), 2, "buyer keeps both NFTs");

        // A whole-unit ERC-20 transfer moves one NFT along with it.
        buyer.send(alice, 1 ether);
        assertEq(IO404Full(O404).balanceOf(alice), 1 ether + 5, "alice gets 1 O404");
        assertEq(IO404Full(O404).erc721BalanceOf(alice), 1, "one NFT minted to alice");
        assertEq(IO404Full(O404).erc721BalanceOf(address(buyer)), 1, "one NFT burned from buyer");

        // A specific NFT moves with transferFrom(self, to, id): the id plus one unit.
        uint256 id;
        for (uint256 i = 1; i <= IO404Full(O404).minted(); i++) {
            if (IO404Full(O404).ownerOf(i) == address(buyer)) id = i;
        }
        buyer.sendNft(alice, id);
        assertEq(IO404Full(O404).ownerOf(id), alice, "alice owns the id");
        assertEq(IO404Full(O404).balanceOf(alice), 2 ether + 5, "and its unit");
    }
}
