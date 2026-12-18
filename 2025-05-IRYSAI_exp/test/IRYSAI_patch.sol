// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
// Reuses the PoC's own attack contract (addr3C) and constants from the original test.
import "./IRYSAI_exp.sol";

// Patch verification for the IRYSAI (May 2025) backdoored transferFrom.
//
// The fix (patch/fix.diff): StandardToken.transferFrom() debits the spender's allowance
// for every caller, instead of only when `msg.sender != _taxWallet` (and the recipient is
// not 0xdead). The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/contracts/CA.sol) compiled with the on-chain contract's exact compiler
// settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is the same
// code the EVM Playground runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2025-05-IRYSAI_exp -vv

interface IIRYSAIFull {
    function balanceOf(address) external view returns (uint256);
    function allowance(address, address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function transfer(address, uint256) external returns (bool);
    function transferFrom(address, address, uint256) external returns (bool);
    function setTaxWallet(address) external;
}

contract IRYSAIPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x746727fc8212ed49510a2cb81ab0486ee6954444.hex";
    IIRYSAIFull constant TOKEN = IIRYSAIFull(IRYSAI);
    IERC20 constant WBNB_TOKEN = IERC20(addr2);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 49994891);
        vm.label(IRYSAI, "IRYSAI");
        vm.label(PancakePair, "IRYSAI/WBNB pair");
    }

    function _applyPatch() internal {
        vm.etch(IRYSAI, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The PoC's setup: deploy the helper and have addr1 make it the tax wallet.
    /// The helper is deployed with CREATE2: the fork state already has code at the
    /// CREATE address the original test uses (CreateCollision). addr3C stores no
    /// deployer, so who deploys it does not change its behaviour.
    function _setupHelper() internal returns (addr3C attC) {
        attC = new addr3C{salt: bytes32(uint256(0x1257))}();
        vm.prank(addr1, addr1);
        TOKEN.setTaxWallet(address(attC));
    }

    /// Control: on the original code the tax-wallet helper drains the pair's WBNB.
    function test_vulnerable_taxWalletDrainsPair() public {
        addr3C attC = _setupHelper();
        uint256 pairWbnbBefore = WBNB_TOKEN.balanceOf(PancakePair);
        uint256 addr3Before = addr3.balance;

        vm.prank(addr3, addr3);
        attC.burn();

        emit log_named_decimal_uint("vulnerable: pair WBNB before", pairWbnbBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair WBNB after", WBNB_TOKEN.balanceOf(PancakePair), 18);
        emit log_named_decimal_uint("vulnerable: addr3 gain (BNB)", addr3.balance - addr3Before, 18);
        assertEq(addr3.balance - addr3Before, 107462996233504225783, "addr3 gets ~107.46 BNB");
        assertGt(pairWbnbBefore - WBNB_TOKEN.balanceOf(PancakePair), 107 ether, "pair WBNB drained");
    }

    /// The same attack on the patched token: the allowance-less transferFrom reverts.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        addr3C attC = _setupHelper();
        uint256 pairWbnbBefore = WBNB_TOKEN.balanceOf(PancakePair);
        uint256 pairTokenBefore = TOKEN.balanceOf(PancakePair);
        uint256 addr3Before = addr3.balance;

        vm.prank(addr3, addr3);
        vm.expectRevert(bytes("ERC20: transfer amount exceeds allowance"));
        attC.burn();

        emit log_named_decimal_uint("patched: pair WBNB after", WBNB_TOKEN.balanceOf(PancakePair), 18);
        emit log_named_decimal_uint("patched: pair IRYSAI after", TOKEN.balanceOf(PancakePair), 9);
        assertEq(WBNB_TOKEN.balanceOf(PancakePair), pairWbnbBefore, "pair keeps its WBNB");
        assertEq(TOKEN.balanceOf(PancakePair), pairTokenBefore, "pair keeps its IRYSAI");
        assertEq(TOKEN.balanceOf(address(attC)), 0, "helper got no IRYSAI");
        assertEq(addr3.balance, addr3Before, "addr3 gains nothing");
    }

    /// The tax wallet is now an ordinary spender: it can move a holder's tokens only
    /// within an approval, and the approval is debited.
    function test_patched_taxWalletSpendsOnlyApprovedAmount() public {
        _applyPatch();
        addr3C attC = _setupHelper();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        deal(IRYSAI, alice, 1_000e9);

        vm.prank(address(attC));
        vm.expectRevert(bytes("ERC20: transfer amount exceeds allowance"));
        TOKEN.transferFrom(alice, bob, 100e9);

        vm.prank(alice);
        TOKEN.approve(address(attC), 100e9);
        vm.prank(address(attC));
        TOKEN.transferFrom(alice, bob, 60e9);
        assertEq(TOKEN.balanceOf(bob), 60e9, "bob received");
        assertEq(TOKEN.balanceOf(alice), 940e9, "alice debited");
        assertEq(TOKEN.allowance(alice, address(attC)), 40e9, "allowance debited");
    }

    /// An honest sell through the PancakeSwap router (transferFrom with the router's
    /// allowance) still works on the patched token and uses up the allowance.
    function test_patched_approvedSellThroughRouterWorks() public {
        _applyPatch();
        address alice = makeAddr("alice");
        uint256 amount = 1_000_000e9;
        deal(IRYSAI, alice, amount);

        vm.startPrank(alice, alice);
        TOKEN.approve(PancakeRouter, amount);
        address[] memory path = new address[](2);
        path[0] = IRYSAI;
        path[1] = addr2;
        IPancakeRouter02(PancakeRouter).swapExactTokensForETHSupportingFeeOnTransferTokens(
            amount, 0, path, alice, block.timestamp
        );
        vm.stopPrank();

        emit log_named_decimal_uint("patched: alice BNB from 1M IRYSAI sell", alice.balance, 18);
        assertGt(alice.balance, 0, "alice received BNB");
        assertEq(TOKEN.balanceOf(alice), 0, "alice sold everything");
        assertEq(TOKEN.allowance(alice, PancakeRouter), 0, "router allowance debited");
    }
}
