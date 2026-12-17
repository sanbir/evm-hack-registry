// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.17;

import "forge-std/Test.sol";
import {UwerxSkimBurnAttack} from "./2023-08-Uwerx.sol";

// Patch verification for the Uwerx (WERX, Aug 2023) skim-burn reserve collapse.
//
// The fix (patch/fix.diff): Uwerx's `_transfer` no longer has the recipient-keyed
// tax/burn branch (`if (to == uniswapPoolAddress) { ... _burn(from, 1%) }`); it moves
// exactly `amount` and emits one Transfer. The
// patched runtime in patch/runtime/<address>.hex is the patched source (patch/src/Uwerx.sol)
// compiled with the on-chain contract's exact compiler settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode.
//
// The attack is the Playground's standalone copy of the DeFiHackLabs sequence
// (test/2023-08-Uwerx.sol: buy WERX, donate WERX to the pair, skim(0x01), sync, sell),
// seeded with the same 20,000 WETH mock flash loan.
//
// Run: _shared/run_poc.sh 2023-08-Uwerx_exp -vv   (all 5 tests: testExploit + the 4 patch tests;
//      add --match-path test/Uwerx_patch.sol to run only the 4 patch tests)

interface IERC20Like {
    function balanceOf(address) external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function approve(address, uint256) external returns (bool);
}

interface IPairLike {
    function getReserves() external view returns (uint112, uint112, uint32);
    function skim(address to) external;
    function sync() external;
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

contract UwerxPatchTest is Test {
    IERC20Like constant WETH = IERC20Like(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2);
    IERC20Like constant WERX = IERC20Like(0x4306B12F8e824cE1fa9604BbD88f2AD4f0FE3c54);
    IRouterLike constant ROUTER = IRouterLike(0x7a250d5630B4cF539739dF2C5dAcb4c659F2488D);
    IPairLike constant PAIR = IPairLike(0xa41529982BcCCDfA1105C6f08024DF787CA758C4);

    uint256 constant LOAN = 20_000 ether;
    string constant PATCHED_RUNTIME = "patch/runtime/0x4306b12f8e824ce1fa9604bbd88f2ad4f0fe3c54.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 17_826_202);
        vm.label(address(WETH), "WETH");
        vm.label(address(WERX), "WERX");
        vm.label(address(ROUTER), "Router");
        vm.label(address(PAIR), "pair");
    }

    function _applyPatch() internal {
        vm.etch(address(WERX), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Runs the attack; returns the attacker's final WETH and the pair's WETH before/after.
    function _attack() internal returns (uint256 attackerWeth, uint256 pairWethBefore, uint256 pairWethAfter) {
        UwerxSkimBurnAttack attacker = new UwerxSkimBurnAttack{salt: bytes32(uint256(0x5e3d))}();
        deal(address(WETH), address(attacker), LOAN);
        pairWethBefore = WETH.balanceOf(address(PAIR));
        attacker.attack();
        attackerWeth = WETH.balanceOf(address(attacker));
        pairWethAfter = WETH.balanceOf(address(PAIR));
    }

    /// Control: on the original token the pair's WERX reserve is burned to dust and its WETH drained.
    function test_vulnerable_poolDrained() public {
        uint256 supplyBefore = WERX.totalSupply();
        (uint256 attackerWeth, uint256 pairWethBefore, uint256 pairWethAfter) = _attack();
        emit log_named_decimal_uint("vulnerable: attacker profit (WETH)", attackerWeth - LOAN, 18);
        emit log_named_decimal_uint("vulnerable: pair WETH before", pairWethBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair WETH after", pairWethAfter, 18);
        emit log_named_decimal_uint("vulnerable: WERX burned", supplyBefore - WERX.totalSupply(), 18);
        assertGt(attackerWeth, LOAN + 174 ether, "attacker takes the pool's ~174.79 WETH");
        assertLt(pairWethAfter, 1 ether, "pair WETH drained");
        assertGt(supplyBefore - WERX.totalSupply(), 44_000 ether, "WERX burned out of the pair");
    }

    /// The patched token: the same attack burns nothing out of the pair and loses money.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 supplyBefore = WERX.totalSupply();
        (uint256 attackerWeth, uint256 pairWethBefore, uint256 pairWethAfter) = _attack();
        emit log_named_decimal_uint("patched: attacker WETH after (loan 20000)", attackerWeth, 18);
        emit log_named_decimal_uint("patched: attacker loss (WETH)", LOAN - attackerWeth, 18);
        emit log_named_decimal_uint("patched: pair WETH before", pairWethBefore, 18);
        emit log_named_decimal_uint("patched: pair WETH after", pairWethAfter, 18);
        assertLt(attackerWeth, LOAN, "attacker must not profit");
        assertGe(pairWethAfter, pairWethBefore, "LPs' WETH must not leave the pair");
        assertEq(WERX.totalSupply(), supplyBefore, "no WERX burned");
    }

    /// skim(0x01) on the patched token sends exactly the excess and leaves the reserve intact.
    function test_patched_skimLeavesReserve() public {
        _applyPatch();
        PAIR.sync();
        (uint112 r0,,) = PAIR.getReserves();
        uint256 donation = 1_000_000 ether;
        deal(address(WERX), address(this), donation);
        WERX.transfer(address(PAIR), donation);

        uint256 supplyBefore = WERX.totalSupply();
        uint256 sinkBefore = WERX.balanceOf(address(0x01));
        PAIR.skim(address(0x01));
        PAIR.sync();
        (uint112 r0After,,) = PAIR.getReserves();

        assertEq(WERX.balanceOf(address(PAIR)), r0, "pair keeps exactly its reserve");
        assertEq(r0After, r0, "sync leaves reserve0 unchanged");
        assertEq(WERX.balanceOf(address(0x01)) - sinkBefore, donation, "0x01 receives the full excess");
        assertEq(WERX.totalSupply(), supplyBefore, "nothing burned");
    }

    /// The patched token still works as an ERC20 and trades on the pair.
    function test_patched_transfersAndSwapsWork() public {
        _applyPatch();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        deal(address(WETH), alice, 1 ether);

        address[] memory path = new address[](2);
        path[0] = address(WETH);
        path[1] = address(WERX);
        vm.startPrank(alice);
        WETH.approve(address(ROUTER), type(uint256).max);
        ROUTER.swapExactTokensForTokensSupportingFeeOnTransferTokens(1 ether, 1, path, alice, block.timestamp);
        uint256 bought = WERX.balanceOf(alice);
        assertGt(bought, 0, "buy works");

        uint256 supplyBefore = WERX.totalSupply();
        WERX.transfer(bob, bought / 2);
        vm.stopPrank();
        assertEq(WERX.balanceOf(bob), bought / 2, "transfer moves the exact amount");
        assertEq(WERX.balanceOf(alice), bought - bought / 2, "sender debited the exact amount");
        assertEq(WERX.totalSupply(), supplyBefore, "supply unchanged");

        path[0] = address(WERX);
        path[1] = address(WETH);
        vm.startPrank(bob);
        WERX.approve(address(ROUTER), type(uint256).max);
        ROUTER.swapExactTokensForTokensSupportingFeeOnTransferTokens(bought / 2, 1, path, bob, block.timestamp);
        vm.stopPrank();
        assertGt(WETH.balanceOf(bob), 0, "sell works");
        assertEq(WERX.balanceOf(bob), 0);
    }
}
