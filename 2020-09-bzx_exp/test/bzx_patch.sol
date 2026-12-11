// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {BzxSelfTransfer} from "./2020-09-bzx.sol";

// Patch verification for the bZx iETH self-transfer duplication (Sep 2020).
//
// The fix (patch/fix.diff) is bZx's own commit 862d44a: _internalTransferFrom reads
// balances[_to] only AFTER it has written balances[_from], instead of caching both up
// front. A self-transfer then credits the already-debited balance and is a no-op.
// The patched runtime in patch/runtime/<address>.hex is the patched LoanTokenLogicWeth
// source compiled with the on-chain contract's exact settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode. The iETH proxy delegatecalls into that logic address.
//
// Run: _shared/run_poc.sh 2020-09-bzx_exp --match-path test/bzx_patch.sol -vv

interface IiETH {
    function mintWithEther(address receiver) external payable returns (uint256 mintAmount);
    function burnToEther(address receiver, uint256 burnAmount) external returns (uint256 loanAmountPaid);
    function transfer(address _to, uint256 _value) external returns (bool);
    function balanceOf(address _who) external view returns (uint256);
    function totalSupply() external view returns (uint256);
}

interface IWETHBalance {
    function balanceOf(address) external view returns (uint256);
}

contract BzxPatchTest is Test {
    IiETH constant IETH = IiETH(0xB983E01458529665007fF7E0CDdeCDB74B967Eb6); // LoanToken proxy
    address constant LOGIC = 0xdE744d544A9d768e96C21B5F087Fc54b776E9b25; // LoanTokenLogicWeth
    IWETHBalance constant WETH = IWETHBalance(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2);
    address constant ATTACKER = 0xd1c0f1316140D6bF1a9e2Eea8a227dAD151F69b7; // BzxSelfTransfer forwards here
    uint256 constant SEED = 200 ether;
    string constant PATCHED_RUNTIME = "patch/runtime/0xde744d544a9d768e96c21b5f087fc54b776e9b25.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 10_852_716 - 1);
        vm.label(address(IETH), "iETH (LoanToken proxy)");
        vm.label(LOGIC, "LoanTokenLogicWeth");
    }

    function _applyPatch() internal {
        vm.etch(LOGIC, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The same attack as the PoC (mint 200 ETH of iETH, self-transfer 4x, burn), run by
    /// the Playground's exploit contract. Returns the attacker's ETH gain and the pool's
    /// WETH balance before/after.
    function _attack() internal returns (uint256 gain, uint256 poolBefore, uint256 poolAfter, uint256 supplyBefore) {
        poolBefore = WETH.balanceOf(address(IETH));
        supplyBefore = IETH.totalSupply();
        uint256 attackerBefore = ATTACKER.balance;
        BzxSelfTransfer exploit = new BzxSelfTransfer();
        vm.deal(address(exploit), SEED); // the simulated flash loan
        exploit.testExploit();
        gain = ATTACKER.balance - attackerBefore;
        poolAfter = WETH.balanceOf(address(IETH));
    }

    /// Control: on the original logic the four self-transfers inflate iETH 16x and the
    /// burn pulls ~3,200 ETH out of the pool for a 200 ETH seed.
    function test_vulnerable_selfTransferDrainsPool() public {
        (uint256 gain, uint256 poolBefore, uint256 poolAfter,) = _attack();
        emit log_named_decimal_uint("vulnerable: attacker received ETH", gain, 18);
        emit log_named_decimal_uint("vulnerable: pool WETH lost", poolBefore - poolAfter, 18);
        assertGt(gain, SEED + 2_999 ether, "vulnerable iETH should pay out ~3,200 ETH");
        assertGt(poolBefore - poolAfter, 2_999 ether, "pool should lose ~3,000 WETH net");
    }

    /// Patched: the same attack only gets its 200 ETH seed back; the pool keeps its WETH.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        (uint256 gain, uint256 poolBefore, uint256 poolAfter, uint256 supplyBefore) = _attack();
        emit log_named_decimal_uint("patched: attacker received ETH", gain, 18);
        emit log_named_decimal_uint("patched: pool WETH before", poolBefore, 18);
        emit log_named_decimal_uint("patched: pool WETH after", poolAfter, 18);
        assertLe(gain, SEED, "attacker must not get more than the seed back");
        assertGe(poolAfter, poolBefore, "lender WETH must not leave the pool");
        assertEq(IETH.totalSupply(), supplyBefore, "everything minted was burned");
    }

    /// Patched: a self-transfer leaves the balance and totalSupply unchanged.
    function test_patched_selfTransferIsNoOp() public {
        _applyPatch();
        address alice = makeAddr("alice");
        vm.deal(alice, 10 ether);
        vm.startPrank(alice);
        uint256 minted = IETH.mintWithEther{value: 10 ether}(alice);
        uint256 supply = IETH.totalSupply();
        assertEq(IETH.balanceOf(alice), minted);
        for (uint256 i = 0; i < 4; i++) {
            assertTrue(IETH.transfer(alice, minted));
        }
        vm.stopPrank();
        emit log_named_decimal_uint("patched: alice iETH after 4 self-transfers", IETH.balanceOf(alice), 18);
        assertEq(IETH.balanceOf(alice), minted, "self-transfer must not change the balance");
        assertEq(IETH.totalSupply(), supply, "self-transfer must not change totalSupply");
    }

    /// Patched: ordinary transfers still move tokens, and the recipient can redeem them.
    function test_patched_transferAndBurnStillWork() public {
        _applyPatch();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        vm.deal(alice, 10 ether);
        vm.startPrank(alice);
        uint256 minted = IETH.mintWithEther{value: 10 ether}(alice);
        uint256 half = minted / 2;
        assertTrue(IETH.transfer(bob, half));
        vm.stopPrank();
        assertEq(IETH.balanceOf(alice), minted - half, "alice debited");
        assertEq(IETH.balanceOf(bob), half, "bob credited");

        vm.prank(bob);
        uint256 paid = IETH.burnToEther(bob, half);
        emit log_named_decimal_uint("patched: bob redeemed ETH for half of alice's mint", paid, 18);
        assertEq(bob.balance, paid);
        assertApproxEqAbs(paid, 5 ether, 1e9, "bob redeems ~5 ETH for half of a 10 ETH mint");
        assertEq(IETH.balanceOf(bob), 0);
    }
}
