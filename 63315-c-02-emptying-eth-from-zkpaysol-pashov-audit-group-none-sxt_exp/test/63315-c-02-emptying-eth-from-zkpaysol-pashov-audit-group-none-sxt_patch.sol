// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ZKPay's isSupported() refuses the
// native token for query payments and handleQueryPayment() has no NATIVE branch any more, as in
// the post-audit ZKPay source (v0.16.1). Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/63315-c-02-emptying-eth-from-zkpaysol-pashov-audit-group-none-sxt.sol";

/// Plain ERC20 double for the honest query path (the PoC file has no transferable token).
contract PatchTestToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }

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

// Patch verification for finding 63315 (C-02, ZKPay credits a NATIVE query payment that was never sent).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/63315-c-02-emptying-eth-from-zkpaysol-pashov-audit-group-none-sxt_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding63315PatchTest is Test {
    address internal constant NATIVE = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same attack, patched ZKPay: query(NATIVE, 10 ETH) with zero ETH attached reverts, so nothing
    /// is credited and nothing can be cancelled out of the contract.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ZKPay zk = e.vuln();
        MiniToken marker = e.marker();
        vm.deal(address(this), 20 ether);

        vm.expectRevert(bytes("AssetIsNotSupportedForThisMethod"));
        e.run{value: 10 ether}();

        // The whole run() is rolled back: no ETH left the caller, nothing was withdrawn.
        assertEq(address(this).balance, 20 ether, "caller keeps its 20 ETH");
        assertEq(e.withdrawnByAttacker(), 0, "attacker withdrew nothing");
        assertEq(marker.balanceOf(SINK), 0, "no drain recorded");
        assertEq(zk.nonce(), 0, "no query was created");

        // Same step against a pool that already holds 10 ETH of honest users' funds:
        // the free NATIVE credit is refused and the pool keeps every wei.
        (bool ok, ) = address(zk).call{value: 10 ether}("");
        assertTrue(ok, "honest funds deposited");
        address attacker = makeAddr("attacker");
        vm.prank(attacker);
        vm.expectRevert(bytes("AssetIsNotSupportedForThisMethod"));
        zk.query{value: 0}(NATIVE, uint248(10 ether));
        assertEq(address(zk).balance, 10 ether, "ZKPay keeps the 10 ETH");
        assertEq(attacker.balance, 0, "attacker got nothing");
    }

    /// An honest ERC20 query still works: the escrow is credited with exactly the tokens that
    /// arrived (balance delta), and ZKPay still accepts ETH.
    function test_patched_erc20QueryStillCredited() public {
        ZKPay zk = new ZKPay();
        PatchTestToken token = new PatchTestToken();
        // Mark the token as a supported payment asset: _assets is the first mapping (slot 0)
        // and PaymentAsset is a single bool. The PoC's ZKPay has no admin setter for this.
        vm.store(address(zk), keccak256(abi.encode(address(token), uint256(0))), bytes32(uint256(1)));

        address user = makeAddr("user");
        token.mint(user, 100e18);
        vm.startPrank(user);
        token.approve(address(zk), 100e18);
        bytes32 h = zk.query(address(token), uint248(40e18));
        vm.stopPrank();

        assertEq(zk.queryEscrow(h), 40e18, "escrow credited with what arrived");
        assertEq(h, keccak256(abi.encode(user, uint256(0))), "query hash from nonce 0");
        assertEq(zk.nonce(), 1, "nonce advanced");
        assertEq(token.balanceOf(address(zk)), 40e18, "tokens pulled into ZKPay");
        assertEq(token.balanceOf(user), 60e18, "user charged exactly 40");

        // ZKPay still receives ETH (honest funds, as in the PoC's seed step).
        vm.deal(address(this), 1 ether);
        (bool ok, ) = address(zk).call{value: 1 ether}("");
        assertTrue(ok, "ETH accepted");
        assertEq(address(zk).balance, 1 ether, "ETH held");
    }

    receive() external payable {}
}
