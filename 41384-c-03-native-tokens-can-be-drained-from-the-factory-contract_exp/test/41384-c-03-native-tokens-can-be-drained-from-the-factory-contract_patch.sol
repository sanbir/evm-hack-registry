// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): crossChainBuy funds
// sendMsg with msg.value - fees - DEPOSIT, so the deposit already paid is not
// forwarded again from the factory balance. Everything else is the vulnerable
// file, including Exploit.run and its checks that the buggy profit was taken.
import "../patch/src/test/41384-c-03-native-tokens-can-be-drained-from-the-factory-contract.sol";

// Patch verification for finding 41384 (Factory.crossChainBuy spends stored fees
// on the message value). The control (the drain succeeds on the original code)
// is the PoC's own test, test/41384-c-03-native-tokens-can-be-drained-from-the-factory-contract_exp.sol.
//
// Run offline: forge test --offline -vv
contract Receiver {
    receive() external payable {}
}

contract Payer {
    receive() external payable {}

    function buy(Factory factory, address dao, address refundTo) external {
        factory.crossChainBuy{value: address(this).balance}(dao, refundTo);
    }
}

contract Finding41384PatchTest is Test {
    /// Same run, patched factory: the caller receives 0.85 ETH back of the 1 ETH
    /// sent, so `profit = balance - msg.value` underflows and the run rolls back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.deal(address(e.factory()), 5 ether);
        vm.deal(address(this), 1 ether);

        vm.expectRevert(stdError.arithmeticError);
        e.run{value: 1 ether}();

        assertEq(address(e.factory()).balance, 5 ether, "factory fees untouched");
        assertEq(address(e.loot()).balance, 0, "loot empty");
        assertEq(address(e.comm()).balance, 0, "message rolled back");
        assertEq(e.profit(), 0, "no profit stored");
        assertEq(address(this).balance, 1 ether, "capital returned");

        // The same buy, without the exploit's profit check: the caller is the DAO
        // and the refund address, and the factory's 5 ETH stays put.
        address attacker = address(0xA11CE);
        vm.prank(attacker);
        e.factory().crossChainBuy{value: 1 ether}(attacker, attacker);
        assertEq(address(e.factory()).balance, 5.1 ether, "0.1 fee retained, old 5 ETH kept");
        assertEq(address(e.comm()).balance, 0.05 ether, "only the message cost");
        assertEq(attacker.balance, 0.85 ether, "0.8 deposit plus 0.05 refund");
        assertEq(address(e.loot()).balance, 0, "loot still empty");

        console2.log("factory after rolled-back run, then a completed buy");
        console2.log(address(e.factory()).balance);
        console2.log("attacker received");
        console2.log(attacker.balance);
    }

    /// An honest buy pays the deposit to the DAO, keeps the 0.1 ETH fee in the
    /// factory, and refunds only the message value above the 0.05 ETH cost.
    function test_patched_honestBuyRetainsFees() public {
        CommLayer comm = new CommLayer();
        Factory factory = new Factory(comm);
        vm.deal(address(factory), 5 ether);

        Receiver dao = new Receiver();
        Payer buyer = new Payer();
        vm.deal(address(buyer), 1 ether);
        buyer.buy(factory, address(dao), address(buyer));

        assertEq(address(dao).balance, 0.8 ether, "dao deposit");
        assertEq(address(buyer).balance, 0.05 ether, "excess message value refunded");
        assertEq(address(comm).balance, 0.05 ether, "message cost");
        assertEq(address(factory).balance, 5.1 ether, "old 5 ETH kept and 0.1 fee retained");

        Receiver dao2 = new Receiver();
        Payer buyer2 = new Payer();
        vm.deal(address(buyer2), 0.95 ether);
        buyer2.buy(factory, address(dao2), address(buyer2));

        assertEq(address(dao2).balance, 0.8 ether, "second deposit");
        assertEq(address(buyer2).balance, 0, "exact payment, no refund");
        assertEq(address(comm).balance, 0.1 ether, "two message costs");
        assertEq(address(factory).balance, 5.2 ether, "both 0.1 fees retained");

        console2.log("factory after two honest buys");
        console2.log(address(factory).balance);
    }
}
