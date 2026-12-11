// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.10;

import "forge-std/Test.sol";

// Patch verification for the CFToken exposed `public _transfer` flaw (BSC, April 2022).
//
// The fix (patch/fix.diff): `CFToken._transfer(address from, address to, uint256 amount)` is
// `internal` instead of `public`. The patched runtime in patch/runtime/<address>.hex is
// patch/src/CFTokenSinglePool_merge.sol compiled with the on-chain CFToken settings (solc 0.6.12,
// optimizer 999 runs; the original source reproduces the on-chain bytecode exactly) by
// crypto-training's scripts/build-poc-patch.mjs: the same code the EVM Playground runs in
// "Patched" mode, etched over CFToken at the PoC's fork block.
//
// The fork state (anvil_state.json) holds only the storage the original PoC touched. The
// functionality tests give an honest holder CF by writing `_tOwned[holder]` (slot 0 mapping).
// The snapshot also lacks the buyback callback's code. A transfer that does not come from a pair
// calls `callback.swapAndLiquify()` whenever the callback holds CF (it does at the fork block), so
// the transfer test puts a one-byte STOP stub at the callback; that buyback swap is unrelated to
// the fix.
//
// Run: _shared/run_poc.sh 2022-04-cftoken_exp -vv

interface ICFTokenPatchTest {
    function _transfer(address from, address to, uint256 amount) external;
    function balanceOf(address account) external view returns (uint256);
    function transfer(address recipient, uint256 amount) external returns (bool);
    function transferFrom(address sender, address recipient, uint256 amount) external returns (bool);
    function approve(address spender, uint256 amount) external returns (bool);
    function allowance(address owner, address spender) external view returns (uint256);
    function useWhiteListSwith() external view returns (bool);
    function buybackAmount() external view returns (uint256);
}

contract CFTokenPatchTest is Test {
    ICFTokenPatchTest internal constant CF = ICFTokenPatchTest(0x8B7218CF6Ac641382D7C723dE8aA173e98a80196);
    address internal constant PAIR = 0x7FdC0D8857c6D90FD79E22511baf059c0c71BF8b; // CF/USDT Pancake pair
    address internal constant ATTACKER = 0x1804c8AB1F12E6bbf3894d4083f33e07309d1f38; // PoC caller (DefaultSender)
    address internal constant FOUNDATION = 0xa9056272Ca777a63ae3A275d7aab078fd90A1691;
    address internal constant CALLBACK = 0x3eCfFcCc4C35CCd71A7c61446c90117fb7995fB1;
    uint256 internal constant DRAIN = 1_000 ether; // 1,000 CF, as in test/cftoken_exp.sol
    uint256 internal constant SLOT_TOWNED = 0; // mapping(address => uint256) _tOwned
    string internal constant PATCHED_RUNTIME = "patch/runtime/0x8b7218cf6ac641382d7c723de8aa173e98a80196.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 16_841_980); // same fork as test/cftoken_exp.sol
        vm.label(address(CF), "CFToken");
        vm.label(PAIR, "CF/USDT pair");
        vm.label(ATTACKER, "attacker");
    }

    function _applyPatch() internal {
        vm.etch(address(CF), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _giveCF(address holder, uint256 amount) internal {
        vm.store(address(CF), keccak256(abi.encode(holder, SLOT_TOWNED)), bytes32(amount));
    }

    // ---------------------------------------------------------------------------------------
    // Control: on the original CFToken anyone can move the pair's CF to themselves.
    function test_vulnerable_anyoneDrainsPair() public {
        uint256 pairBefore = CF.balanceOf(PAIR);
        emit log_named_string("useWhiteListSwith at fork block", CF.useWhiteListSwith() ? "true" : "false");
        vm.prank(ATTACKER);
        CF._transfer(PAIR, ATTACKER, DRAIN);
        emit log_named_decimal_uint("vulnerable: attacker CF", CF.balanceOf(ATTACKER), 18);
        emit log_named_decimal_uint("vulnerable: pair CF lost", pairBefore - CF.balanceOf(PAIR), 18);
        assertEq(CF.balanceOf(ATTACKER), 930 ether, "attacker nets 930 CF");
        assertEq(pairBefore - CF.balanceOf(PAIR), 986 ether, "pair loses 986 CF (1000 - 14 LP refund)");
    }

    // ---------------------------------------------------------------------------------------
    // Patched: _transfer is internal, so its selector no longer exists on CFToken.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        assertEq(keccak256(address(CF).code), keccak256(vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME)))));
        uint256 pairBefore = CF.balanceOf(PAIR);
        uint256 foundationBefore = CF.balanceOf(FOUNDATION);
        uint256 callbackBefore = CF.balanceOf(CALLBACK);
        uint256 buybackBefore = CF.buybackAmount();

        vm.prank(ATTACKER);
        vm.expectRevert(bytes("")); // no function matches the selector: empty revert
        CF._transfer(PAIR, ATTACKER, DRAIN);

        emit log_named_decimal_uint("patched: attacker CF", CF.balanceOf(ATTACKER), 18);
        emit log_named_decimal_uint("patched: pair CF before", pairBefore, 18);
        emit log_named_decimal_uint("patched: pair CF after", CF.balanceOf(PAIR), 18);
        assertEq(CF.balanceOf(ATTACKER), 0, "attacker gets nothing");
        assertEq(CF.balanceOf(PAIR), pairBefore, "pair keeps all its CF");
        assertEq(CF.balanceOf(FOUNDATION), foundationBefore, "no fee to the foundation");
        assertEq(CF.balanceOf(CALLBACK), callbackBefore, "no fee to the buyback callback");
        assertEq(CF.buybackAmount(), buybackBefore, "buybackAmount unchanged");

        // The remaining public path to someone else's CF needs their allowance.
        vm.prank(ATTACKER);
        vm.expectRevert(bytes("ERC20: transfer amount exceeds allowance"));
        CF.transferFrom(PAIR, ATTACKER, DRAIN);
        assertEq(CF.balanceOf(PAIR), pairBefore, "pair still keeps all its CF");
    }

    /// An honest holder can still transfer, and an approved spender can still use transferFrom.
    function test_patched_transferAndTransferFromStillWork() public {
        _applyPatch();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        address spender = makeAddr("spender");
        _giveCF(alice, 100 ether);
        assertGt(CF.balanceOf(CALLBACK), 0); // so every transfer below calls swapAndLiquify()
        vm.etch(CALLBACK, hex"00"); // STOP stub: the snapshot has no code for the callback

        vm.prank(alice);
        assertTrue(CF.transfer(bob, 40 ether));
        assertEq(CF.balanceOf(alice), 60 ether);
        assertEq(CF.balanceOf(bob), 40 ether, "plain transfer, no fee");

        vm.prank(spender);
        vm.expectRevert(bytes("ERC20: transfer amount exceeds allowance"));
        CF.transferFrom(alice, spender, 10 ether);

        vm.prank(alice);
        CF.approve(spender, 25 ether);
        vm.prank(spender);
        assertTrue(CF.transferFrom(alice, bob, 25 ether));
        assertEq(CF.balanceOf(alice), 35 ether);
        assertEq(CF.balanceOf(bob), 65 ether);
        assertEq(CF.allowance(alice, spender), 0, "allowance spent");
        emit log_named_decimal_uint("patched: bob CF after transfer + transferFrom", CF.balanceOf(bob), 18);
    }

    /// A buy (the pair sending CF out, as in a swap) still pays the 7% buy fee.
    function test_patched_buyFromPairStillChargesFee() public {
        _applyPatch();
        address buyer = makeAddr("buyer");
        uint256 pairBefore = CF.balanceOf(PAIR);
        vm.prank(PAIR);
        assertTrue(CF.transfer(buyer, 100 ether));
        emit log_named_decimal_uint("patched: buyer CF after a 100 CF buy", CF.balanceOf(buyer), 18);
        assertEq(CF.balanceOf(buyer), 93 ether, "7% buy fee");
        assertEq(pairBefore - CF.balanceOf(PAIR), 100 ether - 1.4 ether, "pair pays 100, gets 1.4 LP reward");
    }
}
