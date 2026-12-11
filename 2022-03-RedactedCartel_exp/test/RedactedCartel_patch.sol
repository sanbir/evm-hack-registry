// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";

// Patch verification for the Redacted Cartel wxBTRFLY allowance bug (Mar 2022).
//
// The fix (patch/fix.diff): FrozenToken.transferFrom() computes the caller's new
// allowance from allowance(sender, msg.sender) instead of allowance(sender, recipient),
// as OpenZeppelin's ERC20.transferFrom() does. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/wxBTRFLY.sol) compiled
// with the on-chain contract's exact compiler settings, immutables carried over; it is
// built by crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM
// Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2022-03-RedactedCartel_exp --match-path test/RedactedCartel_patch.sol -vv

interface IWxBTRFLY {
    function unFreezeToken() external;
    function balanceOf(address account) external view returns (uint256);
    function approve(address spender, uint256 amount) external returns (bool);
    function allowance(address owner, address spender) external view returns (uint256);
    function transfer(address recipient, uint256 amount) external returns (bool);
    function transferFrom(address sender, address recipient, uint256 amount) external returns (bool);
}

contract RedactedCartelPatchTest is Test {
    IWxBTRFLY constant WXBTRFLY = IWxBTRFLY(0x186E55C0BebD2f69348d94C4A27556d93C5Bd36C);
    string constant PATCHED_RUNTIME = "patch/runtime/0x186e55c0bebd2f69348d94c4a27556d93c5bd36c.hex";

    address constant ALICE = 0x9ee1873ba8383B1D4ac459aBd3c9C006Eaa8800A;
    address constant ALICE_CONTRACT = 0x0f41d34B301E24E549b7445B3f620178bff331be;
    address constant BOB = 0x78186702Bd66905845B469E3b76d4FD63F8722d4;
    address constant OWNER = 0x20B92862dcb9976E0AA11fAE766343B7317aB349; // wxBTRFLY owner

    uint256 constant AMOUNT = 89_011_248_549_237_373_700; // Alice's full balance at the fork block

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 13_908_185);
        vm.label(address(WXBTRFLY), "wxBTRFLY");
        vm.label(ALICE, "Alice");
        vm.label(ALICE_CONTRACT, "AliceContract");
        vm.label(BOB, "Bob");
    }

    function _applyPatch() internal {
        vm.etch(address(WXBTRFLY), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Steps 0-2 of test/RedactedCartel_exp.sol: unfreeze, Alice approves AliceContract,
    /// Bob calls transferFrom(Alice, AliceContract, 0).
    function _forgeAllowance() internal {
        vm.prank(OWNER);
        WXBTRFLY.unFreezeToken();
        vm.prank(ALICE);
        WXBTRFLY.approve(ALICE_CONTRACT, AMOUNT);
        vm.prank(BOB);
        WXBTRFLY.transferFrom(ALICE, ALICE_CONTRACT, 0);
    }

    /// Control: on the original code Bob copies Alice's approval and drains her.
    function test_vulnerable_allowanceHijackDrainsAlice() public {
        uint256 bobBefore = WXBTRFLY.balanceOf(BOB);
        assertEq(WXBTRFLY.balanceOf(ALICE), AMOUNT, "Alice holds the full amount at the fork block");

        _forgeAllowance();
        emit log_named_decimal_uint("vulnerable: allowance(Alice, Bob) after the 0-amount call", WXBTRFLY.allowance(ALICE, BOB), 18);
        assertEq(WXBTRFLY.allowance(ALICE, BOB), AMOUNT, "Bob got Alice's allowance to AliceContract");

        vm.prank(BOB);
        WXBTRFLY.transferFrom(ALICE, BOB, AMOUNT);
        emit log_named_decimal_uint("vulnerable: Alice balance", WXBTRFLY.balanceOf(ALICE), 18);
        emit log_named_decimal_uint("vulnerable: Bob gained", WXBTRFLY.balanceOf(BOB) - bobBefore, 18);
        assertEq(WXBTRFLY.balanceOf(ALICE), 0, "Alice drained");
        assertEq(WXBTRFLY.balanceOf(BOB) - bobBefore, AMOUNT, "Bob took Alice's full balance");
    }

    /// The patched token: the same calls give Bob no allowance, and the drain reverts.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 bobBefore = WXBTRFLY.balanceOf(BOB);

        _forgeAllowance();
        emit log_named_decimal_uint("patched: allowance(Alice, Bob) after the 0-amount call", WXBTRFLY.allowance(ALICE, BOB), 18);
        assertEq(WXBTRFLY.allowance(ALICE, BOB), 0, "Bob gets no allowance");
        assertEq(WXBTRFLY.allowance(ALICE, ALICE_CONTRACT), AMOUNT, "Alice's real approval is untouched");

        vm.prank(BOB);
        vm.expectRevert("ERC20: transfer amount exceeds allowance");
        WXBTRFLY.transferFrom(ALICE, BOB, AMOUNT);

        emit log_named_decimal_uint("patched: Alice balance", WXBTRFLY.balanceOf(ALICE), 18);
        emit log_named_decimal_uint("patched: Bob balance", WXBTRFLY.balanceOf(BOB), 18);
        assertEq(WXBTRFLY.balanceOf(ALICE), AMOUNT, "Alice keeps her full balance");
        assertEq(WXBTRFLY.balanceOf(BOB), bobBefore, "Bob gains nothing");
    }

    /// The patched transferFrom still works for an approved spender and spends exactly its
    /// own allowance; a spender without allowance is rejected.
    function test_patched_approvedSpenderTransferFrom() public {
        _applyPatch();
        vm.prank(OWNER);
        WXBTRFLY.unFreezeToken();

        address carol = makeAddr("carol");
        uint256 part = AMOUNT / 4;

        vm.prank(ALICE);
        WXBTRFLY.approve(ALICE_CONTRACT, 2 * part);

        vm.prank(ALICE_CONTRACT);
        assertTrue(WXBTRFLY.transferFrom(ALICE, carol, part));
        assertEq(WXBTRFLY.balanceOf(carol), part, "carol received the tokens");
        assertEq(WXBTRFLY.balanceOf(ALICE), AMOUNT - part, "Alice debited");
        assertEq(WXBTRFLY.allowance(ALICE, ALICE_CONTRACT), part, "spender's own allowance decremented");
        assertEq(WXBTRFLY.allowance(ALICE, carol), 0, "recipient's allowance untouched");

        // Alice still holds enough, but the spender's remaining allowance is only `part`.
        vm.prank(ALICE_CONTRACT);
        vm.expectRevert("ERC20: transfer amount exceeds allowance");
        WXBTRFLY.transferFrom(ALICE, carol, part + 1);

        vm.prank(ALICE_CONTRACT);
        WXBTRFLY.transferFrom(ALICE, carol, part);
        assertEq(WXBTRFLY.balanceOf(carol), 2 * part);
        assertEq(WXBTRFLY.balanceOf(ALICE), AMOUNT - 2 * part);
        assertEq(WXBTRFLY.allowance(ALICE, ALICE_CONTRACT), 0, "allowance fully spent");

        // A caller with no allowance cannot move anyone's tokens.
        vm.prank(BOB);
        vm.expectRevert("ERC20: transfer amount exceeds allowance");
        WXBTRFLY.transferFrom(ALICE, BOB, 1);
    }

    /// The freeze gate is unchanged: while frozen, an unauthorised caller cannot transferFrom.
    function test_patched_freezeGateUnchanged() public {
        _applyPatch();
        vm.prank(ALICE);
        WXBTRFLY.approve(ALICE_CONTRACT, AMOUNT);
        vm.prank(ALICE_CONTRACT);
        vm.expectRevert("Frozen: token frozen or msg.sender not authorised");
        WXBTRFLY.transferFrom(ALICE, ALICE_CONTRACT, 1);
    }
}
