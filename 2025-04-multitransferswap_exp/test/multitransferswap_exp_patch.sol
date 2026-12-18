// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {MaliciousSwapToken, IMultiTransferSwap} from "./multitransferswap_exp.sol";

// Patch verification for the MultiTransferSwap refund drain (Ethereum, April 2025).
//
// The fix (patch/fix.diff): multiSwapETHForExactTokens() sums every iteration's
// amounts[0] into `spent` and refunds `msg.value - spent`, instead of
// `msg.value - amounts[0] * times` computed from the last iteration only. The patched
// runtime in patch/runtime/<address>.hex is the patched source (patch/src/...) compiled
// with the on-chain contract's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2025-04-multitransferswap_exp --match-path test/multitransferswap_exp_patch.sol -vv

address constant MTS = 0x6518905b5917614383E09bF9E94083f8f679aCd1;
address constant WETH_ADDR = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
address constant LINK_ADDR = 0x514910771AF9Ca656af840dff83E8264EcF986CA;
address constant LINK_WETH = 0xa2107FA5B38d9bbd2C461D6EDf11B11A50F6b974;

interface IERC20Balance {
    function balanceOf(address account) external view returns (uint256);
}

contract MultiTransferSwapPatchTest is Test {
    uint256 constant VICTIM_BALANCE = 344_297_259_391_960_230;
    string constant PATCHED_RUNTIME = "patch/runtime/0x6518905b5917614383e09bf9e94083f8f679acd1.hex";

    receive() external payable {}

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 22_361_153);
        vm.deal(address(this), 0); // profit = this contract's ETH, as in the PoC's balanceLog
        vm.label(MTS, "MultiTransferSwap");
        vm.label(WETH_ADDR, "WETH");
        vm.label(LINK_WETH, "LINK/WETH Pair");
    }

    function _applyPatch() internal {
        vm.etch(MTS, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: the unpatched contract is drained by the PoC's six helper rounds.
    function test_vulnerable_exploitDrainsVictim() public {
        assertEq(MTS.balance, VICTIM_BALANCE);
        for (uint256 i; i < 6; ++i) {
            _deployHelper(i).attack();
        }
        emit log_named_decimal_uint("vulnerable: victim ETH after", MTS.balance, 18);
        emit log_named_decimal_uint("vulnerable: attacker profit", address(this).balance, 18);
        assertLt(MTS.balance, 0.006 ether, "victim drained");
        assertGt(address(this).balance, 0.33 ether, "attacker profits");
    }

    /// The patched contract: the same attack (first helper round) reverts and nothing moves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        MaliciousSwapToken token = _deployHelper(0);
        // The refund is now msg.value minus the ~0.1727 ETH really spent, so the helper
        // cannot repay the flash swap: WETH.transfer reverts with empty data.
        vm.expectRevert(bytes(""));
        token.attack();
        emit log_named_decimal_uint("patched: victim ETH after", MTS.balance, 18);
        emit log_named_decimal_uint("patched: attacker profit", address(this).balance, 18);
        assertEq(MTS.balance, VICTIM_BALANCE, "victim keeps every wei");
        assertEq(address(this).balance, 0, "no profit");
    }

    /// Same attack, but the helper brings its own 0.01 ETH so the flash swap can be repaid:
    /// the attack now completes, the victim still loses nothing and the attacker loses money.
    function test_patched_fundedAttackLosesMoney() public {
        _applyPatch();
        MaliciousSwapToken token = _deployHelper(0);
        vm.deal(address(token), 0.01 ether);
        token.attack();
        emit log_named_decimal_uint("patched+funded: victim ETH after", MTS.balance, 18);
        emit log_named_decimal_uint("patched+funded: ETH back to attacker (seed 0.01)", address(this).balance, 18);
        assertEq(MTS.balance, VICTIM_BALANCE, "victim keeps every wei");
        assertLt(address(this).balance, 0.01 ether, "attacker gets less than its own seed back");
    }

    /// Honest flow: buy 10 LINK twice. The patched refund is exactly msg.value minus the WETH
    /// that went into the pair; the contract's own ETH is untouched.
    function test_patched_honestMultiSwapRefundsExactly() public {
        _applyPatch();
        (uint256 refunded, uint256 spent, uint256 linkOut) = _honestSwap();
        emit log_named_decimal_uint("patched: ETH spent on 2 x 10 LINK", spent, 18);
        emit log_named_decimal_uint("patched: ETH refunded", refunded, 18);
        assertEq(linkOut, 20 ether, "user receives 2 x 10 LINK");
        assertEq(refunded, 1 ether - spent, "refund = msg.value - ETH actually spent");
        assertEq(MTS.balance, VICTIM_BALANCE, "contract balance unchanged");
    }

    /// Control for the honest flow: the original refund is msg.value - amounts[0] * 2 with the
    /// (higher) second-iteration price, so an honest user is under-refunded and the difference
    /// stays in the contract.
    function test_vulnerable_honestMultiSwapUnderRefunds() public {
        (uint256 refunded, uint256 spent,) = _honestSwap();
        emit log_named_decimal_uint("vulnerable: ETH spent on 2 x 10 LINK", spent, 18);
        emit log_named_decimal_uint("vulnerable: ETH refunded", refunded, 18);
        assertLt(refunded, 1 ether - spent, "under-refunded");
        assertEq(MTS.balance, VICTIM_BALANCE + (1 ether - spent - refunded), "difference kept by contract");
    }

    /// The fork state already has code at this test contract's first CREATE address
    /// (CreateCollision, which also breaks the original testExploit), so the PoC's helper
    /// contract is deployed with CREATE2. The helper code is unchanged.
    function _deployHelper(uint256 i) internal returns (MaliciousSwapToken) {
        return new MaliciousSwapToken{salt: keccak256(abi.encode("mts-patch", i))}(address(this));
    }

    function _honestSwap() internal returns (uint256 refunded, uint256 spent, uint256 linkOut) {
        address user = makeAddr("user");
        vm.deal(user, 1 ether);
        address[] memory path = new address[](2);
        path[0] = WETH_ADDR;
        path[1] = LINK_ADDR;
        uint256 pairWethBefore = IERC20Balance(WETH_ADDR).balanceOf(LINK_WETH);
        vm.prank(user);
        IMultiTransferSwap(MTS).multiSwapETHForExactTokens{value: 1 ether}(2, 10 ether, path, user);
        refunded = user.balance;
        spent = IERC20Balance(WETH_ADDR).balanceOf(LINK_WETH) - pairWethBefore;
        linkOut = IERC20Balance(LINK_ADDR).balanceOf(user);
    }
}
