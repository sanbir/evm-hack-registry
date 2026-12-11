// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {SpankChainExploitHelper} from "./SpankChain_exp.sol";

// Patch verification for the SpankChain LedgerChannel reentrancy (October 2018).
//
// The fix (patch/fix.diff): LCOpenTimeout() copies partyA's ETH and token balances into
// locals and zeroes ethBalances[0] / erc20Balances[0] BEFORE the two refund transfers
// (SpankChain's own "reentrancy fixes" commit 55d5e6d, LCOpenTimeout hunk only). The
// patched runtime in patch/runtime/<address>.hex is the patched source (patch/src/...)
// compiled with the on-chain contract's exact compiler settings (solc 0.4.24, optimizer
// 500 runs); it is built by crypto-training's scripts/build-poc-patch.mjs and is the same
// code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2018-10-SpankChain_exp --match-path test/SpankChain_patch.sol -vv

interface ILedgerChannel {
    function createChannel(
        bytes32 _lcID,
        address _partyI,
        uint256 _confirmTime,
        address _token,
        uint256[2] memory _balances
    ) external payable;
    function LCOpenTimeout(bytes32 _lcID) external;
    // getChannel() returns (address[2], uint256[4], uint256[4], uint256[2], 8 more words):
    // all static, so it is read here as 20 words. [0] = partyA, [2] = ethBalances[0],
    // [6] = erc20Balances[0].
    function getChannel(bytes32 id) external view returns (uint256[20] memory);
}

/// A plain ERC20 with the HumanStandardToken transfer/transferFrom semantics, for the
/// honest-user flow.
contract MockToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract SpankChainPatchTest is Test {
    ILedgerChannel constant LC = ILedgerChannel(0xf91546835f756DA0c10cFa0CDA95b15577b84aA7);
    bytes32 constant ATTACK_LC_ID = hex"4e03657aea45a94fc7d47ba826c8d667c0d1e6e33a64a036ec44f58fa12d6c45";
    string constant PATCHED_RUNTIME = "patch/runtime/0xf91546835f756da0c10cfa0cda95b15577b84aa7.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 6_467_248 - 1);
        vm.label(address(LC), "LedgerChannel");
    }

    function _applyPatch() internal {
        vm.etch(address(LC), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The DeFiHackLabs attack from test/SpankChain_exp.sol: the same helper, 32 levels,
    /// funded with the same 5 ETH (deployed with CREATE2, see below). Returns what the helper paid back to this contract.
    function _attack() internal returns (uint256 received, uint256 lcBefore) {
        lcBefore = address(LC).balance;
        vm.deal(address(this), 5 ether);
        // CREATE2: the fork state already holds the PoC's helper at this test contract's
        // first CREATE address (0x5615…b72f), so a plain `new` hits CreateCollision.
        SpankChainExploitHelper h = new SpankChainExploitHelper{salt: bytes32(uint256(0x5ba4c))}();
        h.exploit{value: 5 ether}(32);
        received = address(this).balance;
    }

    /// Control: the unpatched contract pays the same 5 ETH deposit out 32 times.
    function test_vulnerable_reentrancyDrainsLedgerChannel() public {
        (uint256 received, uint256 lcBefore) = _attack();
        emit log_named_decimal_uint("vulnerable: attacker received", received, 18);
        emit log_named_decimal_uint("vulnerable: LedgerChannel lost", lcBefore - address(LC).balance, 18);
        assertEq(received, 160 ether, "32 refunds of 5 ETH");
        assertEq(lcBefore - address(LC).balance, 155 ether, "other channels' ETH drained");
    }

    /// The patched contract: the same attack gets back only its own 5 ETH deposit.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        (uint256 received, uint256 lcBefore) = _attack();
        emit log_named_decimal_uint("patched: attacker received", received, 18);
        emit log_named_decimal_uint("patched: LedgerChannel before", lcBefore, 18);
        emit log_named_decimal_uint("patched: LedgerChannel after", address(LC).balance, 18);
        assertEq(received, 5 ether, "only the attacker's own deposit comes back");
        assertEq(address(LC).balance, lcBefore, "no other channel's ETH leaves");
        assertEq(LC.getChannel(ATTACK_LC_ID)[0], 0, "channel deleted");
    }

    /// The patch keeps the escape hatch working: an unjoined ETH + token channel is
    /// refunded once after its timeout, and only after it.
    function test_patched_openTimeoutRefundsDeposit() public {
        _applyPatch();
        address alice = makeAddr("alice");
        address hub = makeAddr("hub");
        bytes32 id = keccak256("alice-channel");
        MockToken token = new MockToken{salt: bytes32(uint256(1))}(); // CREATE2: see _attack()
        token.mint(alice, 100e18);
        vm.deal(alice, 3 ether);
        uint256 lcBefore = address(LC).balance;

        vm.startPrank(alice);
        token.approve(address(LC), 100e18);
        uint256[2] memory balances = [uint256(2 ether), uint256(100e18)];
        LC.createChannel{value: 2 ether}(id, hub, 1 hours, address(token), balances);
        assertEq(address(LC).balance, lcBefore + 2 ether, "ETH deposited");
        assertEq(token.balanceOf(address(LC)), 100e18, "tokens deposited");

        vm.expectRevert();
        LC.LCOpenTimeout(id); // timeout has not passed yet

        vm.warp(block.timestamp + 1 hours + 1);
        LC.LCOpenTimeout(id);
        vm.stopPrank();

        assertEq(alice.balance, 3 ether, "ETH refunded once");
        assertEq(token.balanceOf(alice), 100e18, "tokens refunded once");
        assertEq(address(LC).balance, lcBefore, "LedgerChannel back to its prior balance");
        uint256[20] memory ch = LC.getChannel(id);
        assertEq(ch[0], 0, "channel deleted (partyA)");
        assertEq(ch[2] + ch[6], 0, "balances cleared");

        vm.prank(alice);
        vm.expectRevert();
        LC.LCOpenTimeout(id); // nothing left to reclaim
    }

    receive() external payable {}
}
