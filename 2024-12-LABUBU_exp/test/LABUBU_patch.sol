// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import "forge-std/Test.sol";
import {AttackerC, PancakeV3Pool, LABUBU, VOVO, wBNB} from "./LABUBU_exp.sol";

// Patch verification for the LABUBU (Dec 2024) self-transfer mint.
//
// The fix (patch/fix.diff): _transfer() reads _balances[recipient] AFTER it has written
// the sender's debited balance, instead of snapshotting both balances up front. When
// sender == recipient the credit is then computed from the debited slot, so a
// self-transfer leaves the balance unchanged.
// The patched runtime in patch/runtime/<address>.hex is the patched source (patch/src/...)
// compiled with the on-chain contract's exact compiler settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2024-12-LABUBU_exp --match-path test/LABUBU_patch.sol -vv

interface ILABUBU {
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function transferFrom(address, address, uint256) external returns (bool);
    function approve(address, uint256) external returns (bool);
    function allowance(address, address) external view returns (uint256);
    function totalSupply() external view returns (uint256);
}

contract LABUBUPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x2ff960f1d9af1a6368c2866f79080c1e0b253997.hex";
    address constant V2_PAIR = 0xb98f5322a91019311af43cf1d938AD0c59A6148a; // VOVO/wBNB
    ILABUBU constant TOKEN = ILABUBU(LABUBU);

    address attacker = makeAddr("attacker");

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 44751945 - 1);
        vm.label(LABUBU, "LABUBU");
        vm.label(PancakeV3Pool, "PancakeV3Pool");
        vm.label(V2_PAIR, "VOVO/wBNB V2 pair");
    }

    function _applyPatch() internal {
        vm.etch(LABUBU, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The PoC's own `new AttackerC()` hits CreateCollision in the fork state (its CREATE
    /// address already has code), so the same contract is deployed with CREATE2.
    function _deployAttacker() internal returns (AttackerC attC) {
        attC = new AttackerC{salt: keccak256("LABUBU_patch")}();
        assertEq(attC.owner(), attacker, "profit is forwarded to the attacker");
    }

    function _wbnb(address a) internal view returns (uint256) {
        return ILABUBU(wBNB).balanceOf(a);
    }

    function _vovo(address a) internal view returns (uint256) {
        return ILABUBU(VOVO).balanceOf(a);
    }

    /// Control: on the original token the same attack mints LABUBU and drains ~17.4 BNB.
    function test_vulnerable_selfTransferMintDrainsPools() public {
        uint256 pairWbnbBefore = _wbnb(V2_PAIR);
        vm.startPrank(attacker);
        AttackerC attC = _deployAttacker();
        attC.attack();
        vm.stopPrank();
        emit log_named_decimal_uint("vulnerable: attacker BNB profit", attacker.balance, 18);
        emit log_named_decimal_uint("vulnerable: VOVO/wBNB pair lost wBNB", pairWbnbBefore - _wbnb(V2_PAIR), 18);
        assertGt(attacker.balance, 17 ether, "vulnerable LABUBU should let the attack cash out > 17 BNB");
    }

    /// The patched token: the same attack reverts on the flash-loan repayment and nothing leaves the pools.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 poolLabubuBefore = TOKEN.balanceOf(PancakeV3Pool);
        uint256 poolVovoBefore = _vovo(PancakeV3Pool);
        uint256 pairWbnbBefore = _wbnb(V2_PAIR);
        uint256 pairVovoBefore = _vovo(V2_PAIR);

        vm.startPrank(attacker);
        AttackerC attC = _deployAttacker();
        vm.expectRevert(bytes("SafeMath: subtraction overflow"));
        attC.attack();
        vm.stopPrank();

        emit log_named_decimal_uint("patched: attacker BNB", attacker.balance, 18);
        emit log_named_uint("patched: V3 pool LABUBU (raw)", TOKEN.balanceOf(PancakeV3Pool));
        emit log_named_decimal_uint("patched: VOVO/wBNB pair wBNB", _wbnb(V2_PAIR), 18);
        assertEq(attacker.balance, 0, "attacker must not profit");
        assertEq(TOKEN.balanceOf(address(attC)), 0, "attacker keeps no LABUBU");
        assertEq(TOKEN.balanceOf(PancakeV3Pool), poolLabubuBefore, "V3 pool LABUBU unchanged");
        assertEq(_vovo(PancakeV3Pool), poolVovoBefore, "V3 pool VOVO unchanged");
        assertEq(_wbnb(V2_PAIR), pairWbnbBefore, "V2 pair wBNB unchanged");
        assertEq(_vovo(V2_PAIR), pairVovoBefore, "V2 pair VOVO unchanged");
    }

    /// With the patch a self-transfer is a balance-neutral no-op, exactly as in a standard ERC20.
    function test_patched_selfTransferIsNoOp() public {
        _applyPatch();
        address alice = makeAddr("alice");
        uint256 amount = 1e17;
        vm.prank(PancakeV3Pool);
        TOKEN.transfer(alice, amount);
        assertEq(TOKEN.balanceOf(alice), amount);

        vm.startPrank(alice);
        for (uint256 i = 0; i < 30; i++) {
            assertTrue(TOKEN.transfer(alice, amount));
        }
        assertEq(TOKEN.balanceOf(alice), amount, "30 self-transfers leave the balance unchanged");

        // A self-transfer is still bounded by the balance.
        vm.expectRevert(bytes("SafeMath: subtraction overflow"));
        TOKEN.transfer(alice, amount + 1);

        // transferFrom to self through an allowance is also neutral (and spends the allowance).
        TOKEN.approve(address(this), amount);
        vm.stopPrank();
        TOKEN.transferFrom(alice, alice, amount);
        assertEq(TOKEN.balanceOf(alice), amount, "self transferFrom leaves the balance unchanged");
        assertEq(TOKEN.allowance(alice, address(this)), 0, "allowance spent");
    }

    /// Ordinary transfers between two accounts move exactly `amount` and conserve the sum.
    function test_patched_transfersBetweenAccountsStillWork() public {
        _applyPatch();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        vm.prank(PancakeV3Pool);
        TOKEN.transfer(alice, 3e17);

        vm.prank(alice);
        TOKEN.transfer(bob, 1e17);
        assertEq(TOKEN.balanceOf(alice), 2e17, "alice debited");
        assertEq(TOKEN.balanceOf(bob), 1e17, "bob credited");

        vm.prank(alice);
        TOKEN.approve(bob, 5e16);
        vm.prank(bob);
        TOKEN.transferFrom(alice, bob, 5e16);
        assertEq(TOKEN.balanceOf(alice), 15e16, "alice debited via transferFrom");
        assertEq(TOKEN.balanceOf(bob), 15e16, "bob credited via transferFrom");
        assertEq(TOKEN.balanceOf(alice) + TOKEN.balanceOf(bob), 3e17, "sum conserved");
    }
}
