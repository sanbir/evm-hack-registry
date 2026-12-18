// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DefaultDepositContract.deposit
// measures the balance before and after transferFrom for every token, so the credit is what
// actually arrived whether or not the owner ever called setCheckBalance. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/17856-token-management-diculties-caused-by-the-addition-of-arbitra.sol";

/// A plain ERC20-like token without a transfer fee, to show that standard tokens are still
/// credited in full. DefaultDepositContract only calls balanceOf, transferFrom and transfer.
contract PlainToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 a) external {
        balanceOf[to] += a;
    }

    function approve(address s, uint256 a) external returns (bool) {
        allowance[msg.sender][s] = a;
        return true;
    }

    function transfer(address to, uint256 a) external returns (bool) {
        balanceOf[msg.sender] -= a;
        balanceOf[to] += a;
        return true;
    }

    function transferFrom(address from, address to, uint256 a) external returns (bool) {
        allowance[from][msg.sender] -= a;
        balanceOf[from] -= a;
        balanceOf[to] += a;
        return true;
    }
}

// Patch verification for finding 17856 (DeGate: a fee-on-transfer deposit is credited in full
// while needCheckBalance is false). The control (the over-credit strands Bob on the original
// code) is the PoC's own test,
// test/17856-token-management-diculties-caused-by-the-addition-of-arbitra_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding17856PatchTest is Test {
    /// Same run, patched deposit contract: Alice's 1000 deposit is credited 900, so the
    /// exploit's check that it was credited the full 1000 fails and the run is rolled back.
    /// Bob, credited only the 900 that arrived from him, can withdraw all of it.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FeeToken token = e.token();
        DefaultDepositContract exchange = e.exchange();
        Bob bob = e.bob();

        // Bob's constructor-time deposit is already measured: 900 arrived, 900 credited.
        assertEq(exchange.credits(address(bob), address(token)), 900 ether, "bob credited what arrived");
        assertEq(token.balanceOf(address(exchange)), 900 ether, "exchange holds bob's 900");

        vm.expectRevert(bytes("overcredit"));
        e.run();

        // Rolled back: Alice has no credit and keeps her 1000, the exchange still covers Bob.
        assertEq(exchange.credits(address(e), address(token)), 0, "alice not credited");
        assertEq(token.balanceOf(address(e)), 1000 ether, "alice keeps her tokens");
        assertEq(token.balanceOf(address(exchange)), 900 ether, "bob's 900 still there");

        // The harm does not happen: Bob withdraws his whole credit.
        bob.withdraw(exchange, token, 900 ether);
        assertEq(token.balanceOf(address(bob)), 900 ether, "bob paid in full");
        assertEq(exchange.credits(address(bob), address(token)), 0, "bob credit cleared");
        assertEq(token.balanceOf(address(exchange)), 0, "exchange solvent, nothing left over");
    }

    /// The attack's steps done by hand on the patched code: Alice deposits 1000 of the fee
    /// token, is credited 900 and can withdraw only that. Bob is still paid in full.
    function test_patched_feeTokenDepositsStaySolvent() public {
        FeeToken token = new FeeToken();
        DefaultDepositContract ex = new DefaultDepositContract(address(0xB0B));
        Bob bob = new Bob();
        address alice = makeAddr("alice");
        token.mint(address(bob), 1000 ether);
        token.mint(alice, 1000 ether);

        bob.deposit(ex, token, 1000 ether); // registers the token permissionlessly
        assertTrue(ex.registered(address(token)), "registered by the depositor");
        assertFalse(ex.needCheckBalance(address(token)), "owner never flagged it");

        vm.startPrank(alice);
        token.approve(address(ex), 1000 ether);
        uint96 credited = ex.deposit(alice, address(token), 1000 ether);
        assertEq(credited, 900 ether, "alice credited net of the 10% fee");
        vm.expectRevert(); // she cannot take Bob's share
        ex.withdraw(address(token), 1000 ether);
        ex.withdraw(address(token), 900 ether);
        vm.stopPrank();

        assertEq(token.balanceOf(alice), 900 ether, "alice got what she put in, net of fee");
        bob.withdraw(ex, token, 900 ether);
        assertEq(token.balanceOf(address(bob)), 900 ether, "bob paid in full");
        assertEq(token.balanceOf(address(ex)), 0, "credits and balance match");
        console2.log("alice credited (wei)");
        console2.log(uint256(credited));
    }

    /// Standard tokens are still credited the full amount, and a token the owner did flag
    /// with setCheckBalance behaves exactly as before (900 credited for 1000 sent).
    function test_patched_standardAndFlaggedTokensStillWork() public {
        DefaultDepositContract ex = new DefaultDepositContract(address(this));

        PlainToken plain = new PlainToken();
        plain.mint(address(this), 500 ether);
        plain.approve(address(ex), 500 ether);
        assertEq(ex.deposit(address(this), address(plain), 500 ether), 500 ether, "plain token in full");
        assertEq(ex.credits(address(this), address(plain)), 500 ether, "credit");
        ex.withdraw(address(plain), 500 ether);
        assertEq(plain.balanceOf(address(this)), 500 ether, "withdrawn");

        FeeToken fee = new FeeToken();
        ex.registerToken(address(fee));
        ex.setCheckBalance(address(fee), true);
        fee.mint(address(this), 1000 ether);
        fee.approve(address(ex), 1000 ether);
        assertEq(ex.deposit(address(this), address(fee), 1000 ether), 900 ether, "flagged token unchanged");
        assertEq(fee.balanceOf(address(ex)), 900 ether, "matches");
    }
}
