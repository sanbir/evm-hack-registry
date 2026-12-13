// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import "./NovaBox_exp.sol";

// Patch verification for the NovaBox (June 2026) dividend-pot drain.
//
// The fix (patch/fix.diff): the ETH fallback and depositTokens() call
// updateAccount(sender) AFTER distributeEth()/distributeTokens() instead of before.
// Before, every deposit saved the depositor's dividend checkpoints, then raised the
// totals with the deposit's own fee (divided by the OLD _totalWei/_totalTokens), and
// only then grew the depositor's contribution, so the next settlement paid the whole
// new contribution on the fee the deposit itself created. This holds for new and
// already-listed depositors alike. The patched runtime in patch/runtime/<address>.hex is
// the patched source (patch/src/NovaBox.sol) compiled with the on-chain contract's
// exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in
// "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-06-NovaBox_exp --match-path test/NovaBox_patch.sol -vv

interface INovaBoxFull {
    function depositTokens(address randomAddr, uint256 randomTicket) external;
    function withdrawEth(uint256 amount) external;
    function contributionsEth(address account) external view returns (uint256);
    function contributionsToken(address account) external view returns (uint256);
    function addedToList(address account) external view returns (bool);
    function ethDivsOwing(address account) external view returns (uint256);
    function last4EthDivPoints(address account) external view returns (uint256);
    function total4EthDivPoints() external view returns (uint256);
}

contract NovaBoxPatchTest is Test {
    INovaBoxFull constant BOX = INovaBoxFull(VULNERABLE_CONTRACT);
    string constant PATCHED_RUNTIME = "patch/runtime/0xbc4191167d4b0251cab5201a527daa8a7d3846b0.hex";
    uint256 constant FLASH_AMOUNT = 427.5 ether;
    uint256 constant NOVA_SEED = 0.001 ether;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 25_281_767);
        vm.label(VULNERABLE_CONTRACT, "NovaBox");
        vm.label(NOVA, "NOVA");
        vm.label(WETH, "WETH");
        vm.label(AAVE_V3_POOL, "Aave V3 Pool");
    }

    function _applyPatch() internal {
        vm.etch(VULNERABLE_CONTRACT, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The PoC's attack, unchanged: root contract seeded with 0.001 NOVA, then run().
    /// Deployed with CREATE2: the fork state already has code at this test contract's
    /// first CREATE address (the original testExploit hits CreateCollision there).
    function _deployRoot() internal returns (NovaBoxRoot root) {
        root = new NovaBoxRoot{salt: bytes32(uint256(0x4e6f7661))}(payable(ATTACKER), FLASH_AMOUNT);
        deal(NOVA, address(root), NOVA_SEED);
    }

    /// Control: the unpatched NovaBox pays the attacker ~56.73 ETH out of its pot.
    function test_vulnerable_exploitDrainsDividendPot() public {
        uint256 boxBefore = VULNERABLE_CONTRACT.balance;
        uint256 attackerBefore = ATTACKER.balance;
        NovaBoxRoot root = _deployRoot();
        root.run();
        uint256 profit = ATTACKER.balance - attackerBefore;
        emit log_named_decimal_uint("vulnerable: NovaBox ETH before", boxBefore, 18);
        emit log_named_decimal_uint("vulnerable: NovaBox ETH after", VULNERABLE_CONTRACT.balance, 18);
        emit log_named_decimal_uint("vulnerable: attacker profit", profit, 18);
        assertGt(profit, 56 ether, "vulnerable NovaBox should be drained");
        assertLt(VULNERABLE_CONTRACT.balance, boxBefore - 56 ether, "pot should lose the profit");
    }

    /// Patched: the same attack gets no dividend, cannot repay Aave, and the whole tx reverts.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 boxBefore = VULNERABLE_CONTRACT.balance;
        uint256 attackerBefore = ATTACKER.balance;
        uint256 listedBefore = uint256(vm.load(VULNERABLE_CONTRACT, bytes32(uint256(6)))); // lastIndex
        NovaBoxRoot root = _deployRoot();

        vm.expectRevert(bytes(""));
        root.run();

        emit log_named_decimal_uint("patched: NovaBox ETH before", boxBefore, 18);
        emit log_named_decimal_uint("patched: NovaBox ETH after", VULNERABLE_CONTRACT.balance, 18);
        assertEq(VULNERABLE_CONTRACT.balance, boxBefore, "NovaBox keeps all its ETH");
        assertEq(ATTACKER.balance, attackerBefore, "attacker gains nothing");
        assertEq(uint256(vm.load(VULNERABLE_CONTRACT, bytes32(uint256(6)))), listedBefore, "investor list unchanged");
    }

    /// Patched: a new member's join no longer creates a dividend claim. Simulates the attack
    /// steps directly from an EOA (no flash loan) to show the owed amount is zero.
    function test_patched_newMemberOwesNoBacklog() public {
        _applyPatch();
        address alice = makeAddr("alice");
        deal(NOVA, alice, NOVA_SEED);
        vm.deal(alice, FLASH_AMOUNT);

        vm.startPrank(alice, alice);
        INovaToken(NOVA).approve(VULNERABLE_CONTRACT, NOVA_SEED);
        BOX.depositTokens(alice, 0);
        (bool ok,) = VULNERABLE_CONTRACT.call{value: FLASH_AMOUNT}("");
        assertTrue(ok, "deposit");
        assertTrue(BOX.addedToList(alice), "alice is listed");
        assertEq(BOX.last4EthDivPoints(alice), BOX.total4EthDivPoints(), "checkpoint = current total");
        assertEq(BOX.ethDivsOwing(alice), 0, "no dividend for joining");

        uint256 credited = BOX.contributionsEth(alice);
        uint256 balBefore = alice.balance;
        BOX.withdrawEth(credited);
        vm.stopPrank();
        uint256 got = alice.balance - balBefore;
        emit log_named_decimal_uint("patched: alice deposited", FLASH_AMOUNT, 18);
        emit log_named_decimal_uint("patched: alice withdrew", got, 18);
        assertEq(got, credited * 89 / 100, "only 89% of the credited principal comes back");
    }

    /// Patched: a listed member still earns dividends from fees paid AFTER it joined.
    function test_patched_memberStillEarnsLaterDividends() public {
        _applyPatch();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        deal(NOVA, alice, 1000 ether);
        vm.deal(alice, 10 ether);
        vm.deal(bob, 10 ether);

        vm.startPrank(alice, alice);
        INovaToken(NOVA).approve(VULNERABLE_CONTRACT, 1000 ether);
        BOX.depositTokens(alice, 0);
        (bool ok,) = VULNERABLE_CONTRACT.call{value: 10 ether}("");
        assertTrue(ok, "alice deposit");
        vm.stopPrank();
        assertEq(BOX.ethDivsOwing(alice), 0, "nothing owed right after joining");

        // bob (not a member) deposits ETH: its 4%/6% fee is shared among listed members.
        vm.prank(bob, bob);
        (ok,) = VULNERABLE_CONTRACT.call{value: 10 ether}("");
        assertTrue(ok, "bob deposit");
        uint256 owed = BOX.ethDivsOwing(alice);
        emit log_named_decimal_uint("patched: alice dividend from bob's deposit", owed, 18);
        assertGt(owed, 0, "alice earns from later fees");
        assertLt(owed, 1 ether, "bounded by bob's 10% fee");

        uint256 credited = BOX.contributionsEth(alice);
        uint256 balBefore = alice.balance;
        vm.prank(alice, alice);
        BOX.withdrawEth(credited);
        assertEq(alice.balance - balBefore, owed + credited * 89 / 100, "dividend paid with the withdrawal");
    }

    /// The variant an "on first listing only" fix misses: join with dust, then make the
    /// large deposit as an already-listed member and withdraw it at once.
    /// Returns the ETH the member got back from the large deposit (settlement + withdrawal).
    function _listedMemberLargeDepositRoundTrip(address who) internal returns (uint256 returned, uint256 credited) {
        deal(NOVA, who, NOVA_SEED);
        vm.deal(who, FLASH_AMOUNT + 0.01 ether);

        vm.startPrank(who, who);
        INovaToken(NOVA).approve(VULNERABLE_CONTRACT, NOVA_SEED);
        BOX.depositTokens(who, 0);
        (bool ok,) = VULNERABLE_CONTRACT.call{value: 0.01 ether}(""); // dust deposit: now listed
        assertTrue(ok, "dust deposit");
        assertTrue(BOX.addedToList(who), "listed after the dust deposit");

        uint256 balBefore = who.balance;
        (ok,) = VULNERABLE_CONTRACT.call{value: FLASH_AMOUNT}(""); // large deposit as a listed member
        assertTrue(ok, "large deposit");
        credited = BOX.contributionsEth(who);
        BOX.withdrawEth(credited);
        vm.stopPrank();
        returned = who.balance + FLASH_AMOUNT - balBefore;
    }

    /// Control: on the original code an already-listed member is paid on its own deposit's fee.
    function test_vulnerable_existingMemberLargeDepositProfits() public {
        address carol = makeAddr("carol");
        (uint256 returned,) = _listedMemberLargeDepositRoundTrip(carol);
        emit log_named_decimal_uint("vulnerable: listed member deposited", FLASH_AMOUNT, 18);
        emit log_named_decimal_uint("vulnerable: listed member got back", returned, 18);
        assertGt(returned, FLASH_AMOUNT + 56 ether, "original code pays the self-created fee jump");
    }

    /// Patched: the same round trip by an already-listed member returns only 89% of its
    /// credit plus its share of its own deposit's fee on the dust it held before.
    function test_patched_existingMemberLargeDepositNoProfit() public {
        _applyPatch();
        address carol = makeAddr("carol");
        (uint256 returned, uint256 credited) = _listedMemberLargeDepositRoundTrip(carol);
        emit log_named_decimal_uint("patched: listed member deposited", FLASH_AMOUNT, 18);
        emit log_named_decimal_uint("patched: listed member got back", returned, 18);
        assertLt(returned, FLASH_AMOUNT, "no profit from depositing and withdrawing at once");
        assertLe(returned, credited * 89 / 100 + 0.01 ether, "89% of the credit plus a dust-sized dividend");
    }
}
