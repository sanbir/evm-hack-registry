// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";

// Patch verification for the ADC MainPool drain (Feb 2024).
//
// The fix (patch/fix.diff): MainPool.calcStepIncome() goes from `public` to `internal`.
// Its only caller in the verified source is MainPool's own calcStepByList() (the referral
// step payout), so outsiders can no longer credit a player with step income of their
// choosing. The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/MainPool.sol) compiled with the on-chain contract's exact compiler settings;
// it is built by crypto-training's scripts/build-poc-patch.mjs and is the same code the
// EVM Playground runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2024-02-ADC_exp --match-path test/ADC_patch.sol -vv

interface IADCTicket {
    function buyADC() external payable;
}

interface IADCMainPool {
    struct Player {
        uint256 ticketInCost;
        uint256 withdrawAmount;
        uint256 startTime;
        uint256 totalSettled;
        uint256 staticIncome;
        uint256 lastCalcSITime;
        uint256 dynamicIncome;
        uint256 stepIncome;
        bool isActive;
        bool isAlreadGetIns;
    }

    function joinGame(address parentAddr) external payable;
    function calcStepIncome(uint256 pid_, uint256 value_, uint8 dividendAccount_) external;
    function withdraw() external;
    function settlementStatic() external;
    function getRID() external view returns (uint256);
    function plyr(uint256 rid, uint256 pid) external view returns (Player memory);
    function plyrID(address who) external view returns (uint256);
}

IADCTicket constant TICKET = IADCTicket(0xaE2C7af5fc2dDF45e6250a4C5495e61afC7AcF50);
IADCMainPool constant MAINPOOL = IADCMainPool(0xdE46fcF6aB7559E4355b8eE3D7fBa0f2730CDdd8);

/// The DeFiHackLabs `Help` contract from test/ADC_exp.sol (logs removed): its constructor
/// buys the ADC ticket, joins the game as player 529 and calls the unguarded
/// calcStepIncome(); startwith() withdraws.
contract ADCHelp {
    constructor() payable {
        TICKET.buyADC{value: 3 ether}();
        MAINPOOL.joinGame{value: 15 ether}(address(msg.sender));
        MAINPOOL.calcStepIncome(529, 36_099_999_999_999_999_900, 100);
    }

    function startwith() external {
        MAINPOOL.withdraw();
    }

    receive() external payable {}
}

contract ADCPatchTest is Test {
    // The fork state already has code at this test contract's first CREATE address
    // (CreateCollision, which also breaks the original test/ADC_exp.sol), so Help is
    // deployed with CREATE2 and a fixed salt.
    bytes32 constant SALT = keccak256("ADC patch test");
    string constant PATCHED_RUNTIME = "patch/runtime/0xde46fcf6ab7559e4355b8ee3d7fba0f2730cddd8.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 19_138_640);
        vm.label(address(MAINPOOL), "MainPool");
        vm.label(address(TICKET), "Ticket");
    }

    function _applyPatch() internal {
        vm.etch(address(MAINPOOL), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: on the original MainPool the attack withdraws 36.1 ETH of fabricated income.
    function test_vulnerable_fabricatedIncomeDrainsPool() public {
        uint256 poolBefore = address(MAINPOOL).balance;
        ADCHelp help = new ADCHelp{value: 18 ether, salt: SALT}();
        help.startwith();
        emit log_named_decimal_uint("vulnerable: Help balance after withdraw", address(help).balance, 18);
        emit log_named_decimal_uint("vulnerable: MainPool net loss", poolBefore - address(MAINPOOL).balance, 18);
        assertEq(address(help).balance, 36_099_999_999_999_999_900, "fabricated income paid out");
        assertEq(poolBefore - address(MAINPOOL).balance, 21_099_999_999_999_999_900, "pool drained");
    }

    /// The patched MainPool: the same calcStepIncome() call has no function to hit, so
    /// Help's constructor reverts and the treasury keeps its ETH.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 poolBefore = address(MAINPOOL).balance;
        uint256 mineBefore = address(this).balance;
        address predicted = vm.computeCreate2Address(SALT, keccak256(type(ADCHelp).creationCode));

        vm.expectRevert(bytes(""));
        new ADCHelp{value: 18 ether, salt: SALT}();

        emit log_named_decimal_uint("patched: MainPool balance before", poolBefore, 18);
        emit log_named_decimal_uint("patched: MainPool balance after", address(MAINPOOL).balance, 18);
        assertEq(address(MAINPOOL).balance, poolBefore, "pool keeps its ETH");
        assertEq(address(this).balance, mineBefore, "attacker capital never left: no profit");
        assertEq(MAINPOOL.plyrID(predicted), 0, "no player was registered");
        assertEq(MAINPOOL.plyr(MAINPOOL.getRID(), 529).stepIncome, 0, "no step income was fabricated");

        // A direct call from an outsider fails the same way.
        vm.expectRevert(bytes(""));
        MAINPOOL.calcStepIncome(1, 1 ether, 100);
    }

    /// The patch keeps the game working: an honest player buys a ticket, joins, accrues
    /// static income over two days, settles it and withdraws it.
    function test_patched_honestPlayerJoinsSettlesAndWithdraws() public {
        _applyPatch();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        vm.deal(alice, 18 ether);

        vm.startPrank(alice, alice);
        TICKET.buyADC{value: 3 ether}();
        MAINPOOL.joinGame{value: 15 ether}(bob);
        uint256 pid = MAINPOOL.plyrID(alice);
        assertGt(pid, 0, "alice registered");
        IADCMainPool.Player memory p = MAINPOOL.plyr(MAINPOOL.getRID(), pid);
        assertEq(p.ticketInCost, 15 ether, "deposit recorded");
        assertTrue(p.isActive, "alice active");
        assertEq(p.totalSettled, 0, "nothing settled yet");

        vm.warp(block.timestamp + 2 days + 1);
        MAINPOOL.settlementStatic();
        uint256 settled = MAINPOOL.plyr(MAINPOOL.getRID(), pid).totalSettled;
        assertGt(settled, 0, "static income accrued");

        uint256 aliceBefore = alice.balance;
        uint256 poolBefore = address(MAINPOOL).balance;
        MAINPOOL.withdraw();
        vm.stopPrank();

        emit log_named_decimal_uint("patched: alice settled income", settled, 18);
        emit log_named_decimal_uint("patched: alice withdrew", alice.balance - aliceBefore, 18);
        assertEq(alice.balance - aliceBefore, settled, "alice is paid her settled income");
        assertEq(poolBefore - address(MAINPOOL).balance, settled, "paid from the pool");
    }

    receive() external payable {}
}
