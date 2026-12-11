// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.10;

import "forge-std/Test.sol";

// Patch verification for the Qubit QBridge exploit (Jan 2022).
//
// The fix (patch/fix.diff): QBridgeHandler.deposit() -- the ERC20 entry point -- now
// requires `tokenAddress != ETH` before the whitelist check. The ETH resource maps to the
// `ETH = address(0)` sentinel, so deposit() could only "pull" it with a transferFrom call
// to an address with no code, which succeeds without moving anything. Native ETH has to
// go through depositETH(), which checks msg.value.
//
// The patched runtime in patch/runtime/<address>.hex is the patched source (patch/src/...)
// compiled with the on-chain contract's exact compiler settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode. It is etched over the handler's logic contract; the handler
// proxy keeps its storage.
//
// Run: _shared/run_poc.sh 2022-01-Qubit_exp --match-path test/Qubit_patch.sol -vv

interface IQBridgeP {
    function deposit(uint8 destinationDomainID, bytes32 resourceID, bytes calldata data) external payable;
    function depositETH(uint8 destinationDomainID, bytes32 resourceID, bytes calldata data) external payable;
    function setResource(address handlerAddress, bytes32 resourceID, address tokenAddress) external;
    function _depositCounts(uint8 domainID) external view returns (uint64);
    function fee() external view returns (uint128);
    function owner() external view returns (address);
}

interface IQBridgeHandlerP {
    function resourceIDToTokenContractAddress(bytes32) external view returns (address);
    function contractWhitelist(address) external view returns (bool);
    function minAmounts(bytes32, uint256) external view returns (uint256);
}

/// Minimal ERC20 for the honest ERC20-deposit flow.
contract PatchTestToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract QubitPatchTest is Test {
    IQBridgeP constant QBRIDGE = IQBridgeP(0x20E5E35ba29dC3B540a1aee781D0814D5c77Bce6); // proxy
    address constant HANDLER = 0x17B7163cf1Dbd286E262ddc68b553D899B93f526; // proxy (storage)
    address constant HANDLER_IMPL = 0x80D1486eF600cc56d4df9ed33bAF53C60D5A629b; // logic (etched)
    address constant ATTACKER = 0xD01Ae1A708614948B2B5e0B7AB5be6AFA01325c7;
    string constant PATCHED_RUNTIME = "patch/runtime/0x80d1486ef600cc56d4df9ed33baf53c60d5a629b.hex";

    // The bridge's ETH resource, and the attacker's payload: option 105, amount 190e18, recipient.
    bytes32 constant ETH_RESOURCE_ID = hex"00000000000000000000002f422fe9ea622049d6f73f81a906b9b8cff03b7f01";
    bytes constant ATTACK_DATA =
        hex"000000000000000000000000000000000000000000000000000000000000006900000000000000000000000000000000000000000000000a4cc799563c380000000000000000000000000000d01ae1a708614948b2b5e0b7ab5be6afa01325c7";

    bytes32 constant DEPOSIT_TOPIC = keccak256("Deposit(uint8,bytes32,uint64,address,bytes)");

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 14_090_169);
        vm.label(address(QBRIDGE), "QBridge");
        vm.label(HANDLER, "QBridgeHandler");
    }

    function _applyPatch() internal {
        vm.etch(HANDLER_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _depositEvents() internal returns (uint256 n) {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].emitter == address(QBRIDGE) && logs[i].topics[0] == DEPOSIT_TOPIC) n++;
        }
    }

    /// Control: on the original code the attacker gets a Deposit record (nonce 86) for
    /// 190e18 of the ETH resource without paying anything.
    function test_vulnerable_depositRecordedWithoutPayment() public {
        assertEq(IQBridgeHandlerP(HANDLER).resourceIDToTokenContractAddress(ETH_RESOURCE_ID), address(0));
        assertTrue(IQBridgeHandlerP(HANDLER).contractWhitelist(address(0)));
        assertEq(uint256(QBRIDGE.fee()), 0);

        uint64 nonceBefore = QBRIDGE._depositCounts(1);
        uint256 attackerEth = ATTACKER.balance;
        uint256 handlerEth = HANDLER.balance;

        vm.recordLogs();
        vm.prank(ATTACKER);
        QBRIDGE.deposit(1, ETH_RESOURCE_ID, ATTACK_DATA);

        emit log_named_uint("vulnerable: deposit nonce before", nonceBefore);
        emit log_named_uint("vulnerable: deposit nonce after", QBRIDGE._depositCounts(1));
        assertEq(_depositEvents(), 1, "Deposit event for 190e18 is emitted");
        assertEq(QBRIDGE._depositCounts(1), nonceBefore + 1, "nonce 85 -> 86");
        assertEq(ATTACKER.balance, attackerEth, "attacker paid nothing");
        assertEq(HANDLER.balance, handlerEth, "nothing was locked in the handler");
    }

    /// Patched: the same call reverts, so no Deposit record exists for the relayers to honour.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint64 nonceBefore = QBRIDGE._depositCounts(1);
        uint256 attackerEth = ATTACKER.balance;
        uint256 handlerEth = HANDLER.balance;

        vm.recordLogs();
        vm.prank(ATTACKER);
        vm.expectRevert(bytes("QBridgeHandler: use depositETH for ETH"));
        QBRIDGE.deposit(1, ETH_RESOURCE_ID, ATTACK_DATA);

        emit log_named_uint("patched: deposit nonce before", nonceBefore);
        emit log_named_uint("patched: deposit nonce after", QBRIDGE._depositCounts(1));
        assertEq(_depositEvents(), 0, "no Deposit event");
        assertEq(QBRIDGE._depositCounts(1), nonceBefore, "nonce unchanged");
        assertEq(ATTACKER.balance, attackerEth);
        assertEq(HANDLER.balance, handlerEth);
    }

    /// Patched: an honest native-ETH deposit through depositETH() still works.
    function test_patched_depositETHStillWorks() public {
        _applyPatch();
        address alice = makeAddr("alice");
        uint256 amount = 1 ether;
        uint256 minAmount = IQBridgeHandlerP(HANDLER).minAmounts(ETH_RESOURCE_ID, 105);
        if (amount < minAmount) amount = minAmount;
        vm.deal(alice, amount);

        uint64 nonceBefore = QBRIDGE._depositCounts(1);
        uint256 handlerEth = HANDLER.balance;

        vm.recordLogs();
        vm.prank(alice);
        QBRIDGE.depositETH{value: amount}(1, ETH_RESOURCE_ID, abi.encode(uint256(105), amount));

        emit log_named_decimal_uint("patched: ETH locked by depositETH", HANDLER.balance - handlerEth, 18);
        assertEq(HANDLER.balance, handlerEth + amount, "ETH locked in the handler");
        assertEq(QBRIDGE._depositCounts(1), nonceBefore + 1, "nonce bumped");
        assertEq(_depositEvents(), 1, "Deposit event");
        assertEq(alice.balance, 0);
    }

    /// Patched: an honest ERC20 deposit through deposit() still pulls the tokens.
    function test_patched_erc20DepositStillWorks() public {
        _applyPatch();
        PatchTestToken token = new PatchTestToken();
        bytes32 rid = keccak256("patch-test-erc20-resource");
        vm.prank(QBRIDGE.owner());
        QBRIDGE.setResource(HANDLER, rid, address(token));

        address bob = makeAddr("bob");
        token.mint(bob, 100 ether);
        vm.prank(bob);
        token.approve(HANDLER, 100 ether);

        uint64 nonceBefore = QBRIDGE._depositCounts(1);
        vm.recordLogs();
        vm.prank(bob);
        QBRIDGE.deposit(1, rid, abi.encode(uint256(105), uint256(100 ether)));

        emit log_named_decimal_uint("patched: tokens locked by deposit", token.balanceOf(HANDLER), 18);
        assertEq(token.balanceOf(HANDLER), 100 ether, "tokens pulled into the handler");
        assertEq(token.balanceOf(bob), 0);
        assertEq(QBRIDGE._depositCounts(1), nonceBefore + 1, "nonce bumped");
        assertEq(_depositEvents(), 1, "Deposit event");
    }
}
