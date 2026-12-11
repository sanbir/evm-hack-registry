// SPDX-License-Identifier: MIT
pragma solidity 0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PrelaunchPoints._claim
// snapshots the contract's ETH balance before the LRT swap and mints lpETH only for
// the difference, the ETH form of the balance-delta fix LoopFi shipped after the
// audit (loop-prelaunch-contracts commit e1cd020). Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/33354-h-01-availability-of-deposit-invariant-can-be-bypassed-code4.sol";

// Patch verification for AuditVault finding 33354 (LoopFi H-01). The control (the
// attack succeeds on the original code) is the PoC's own test,
// test/33354-h-01-availability-of-deposit-invariant-can-be-bypassed-code4_exp.sol.
//
// Run offline: forge test --offline -vv
contract PrelaunchPointsPatchTest is Test {
    address internal constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    bytes32 internal constant REF = bytes32(uint256(1));

    address internal attacker = address(0xA11ACC);
    address internal stranger = address(0x57A417);
    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B);

    function _transformData(address _token, uint256 _amount) internal pure returns (bytes memory) {
        return abi.encodePacked(
            TRANSFORM_SELECTOR, uint256(uint160(_token)), uint256(uint160(ETH_SENTINEL)), _amount
        );
    }

    /// Same attack, patched PrelaunchPoints. The Playground reaches claim() by seeding
    /// startClaimDate; here the real owner flow does it: the Exploit (the owner, since
    /// it deployed PrelaunchPoints) runs convertAllETH after the 7-day timelock.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        PrelaunchPoints prelaunch = exploit.prelaunch();
        MockLpETH lpETH = exploit.lpETH();

        vm.warp(block.timestamp + 7 days + 1);
        vm.prank(address(exploit));
        prelaunch.convertAllETH();
        vm.warp(block.timestamp + 1);

        vm.deal(address(this), 11 ether);
        // The claim now mints 1 lpETH, so the PoC's own over-mint check fails and the
        // whole run (donation, swap, claim) is rolled back.
        vm.expectRevert(bytes("no over-mint"));
        exploit.run{value: 11 ether}();

        assertEq(lpETH.balanceOf(address(exploit)), 0, "no lpETH minted");
        assertEq(lpETH.totalSupply(), 0, "lpETH supply unchanged");
        assertEq(prelaunch.balances(address(exploit), address(exploit.lrt())), 1 ether, "position untouched");
        assertEq(address(this).balance, 11 ether, "attacker ETH returned by the revert");
    }

    /// The harm itself, without the Exploit's own assertion: stray ETH sits in the
    /// patched contract and a 1-LRT claim mints exactly 1 lpETH; the 10 ETH stays put.
    function test_patched_strayEthNotSwept() public {
        (PrelaunchPoints prelaunch, MockLpETH lpETH,, LRToken lrt) = _deploy();

        lrt.mint(attacker, 1 ether);
        vm.startPrank(attacker);
        lrt.approve(address(prelaunch), 1 ether);
        prelaunch.lock(address(lrt), 1 ether, REF);
        vm.stopPrank();

        prelaunch.setLoopAddresses(address(lpETH), address(0xDEAD));
        vm.warp(block.timestamp + 7 days + 1);
        prelaunch.convertAllETH();
        vm.warp(block.timestamp + 1);

        vm.deal(stranger, 10 ether);
        vm.prank(stranger);
        (bool ok,) = address(prelaunch).call{value: 10 ether}("");
        require(ok, "stray donation failed");

        vm.prank(attacker);
        prelaunch.claim(address(lrt), 100, PrelaunchPoints.Exchange.TransformERC20, _transformData(address(lrt), 1 ether));

        emit log_named_decimal_uint("lpETH minted to attacker", lpETH.balanceOf(attacker), 18);
        emit log_named_decimal_uint("ETH left in PrelaunchPoints", address(prelaunch).balance, 18);
        assertEq(lpETH.balanceOf(attacker), 1 ether, "1:1 for the swapped LRT only");
        assertEq(address(prelaunch).balance, 10 ether, "stray ETH not swept");
    }

    /// Honest users: an ETH locker claims its pro-rata lpETH, an LRT locker claims half
    /// and then stakes the rest, each getting exactly the ETH its swap bought.
    function test_patched_claimsStillWork() public {
        (PrelaunchPoints prelaunch, MockLpETH lpETH, MockLpETHVault vault, LRToken lrt) = _deploy();

        vm.deal(alice, 5 ether);
        vm.prank(alice);
        prelaunch.lockETH{value: 5 ether}(REF);

        lrt.mint(bob, 4 ether);
        vm.startPrank(bob);
        lrt.approve(address(prelaunch), 4 ether);
        prelaunch.lock(address(lrt), 4 ether, REF);
        vm.stopPrank();

        prelaunch.setLoopAddresses(address(lpETH), address(vault));
        vm.warp(block.timestamp + 7 days + 1);
        prelaunch.convertAllETH();
        assertEq(prelaunch.totalLpETH(), 5 ether, "locked ETH converted");
        vm.warp(block.timestamp + 1);

        vm.prank(alice);
        prelaunch.claim(ETH_SENTINEL, 0, PrelaunchPoints.Exchange.UniswapV3, "");
        assertEq(lpETH.balanceOf(alice), 5 ether, "ETH locker gets its lpETH");

        vm.prank(bob);
        prelaunch.claim(address(lrt), 50, PrelaunchPoints.Exchange.TransformERC20, _transformData(address(lrt), 2 ether));
        assertEq(lpETH.balanceOf(bob), 2 ether, "half the LRT claimed 1:1");
        assertEq(prelaunch.balances(bob, address(lrt)), 2 ether, "rest still locked");

        vm.prank(bob);
        prelaunch.claimAndStake(address(lrt), 100, PrelaunchPoints.Exchange.TransformERC20, _transformData(address(lrt), 2 ether));
        assertEq(vault.balanceOf(bob), 2 ether, "rest staked 1:1");
        assertEq(prelaunch.balances(bob, address(lrt)), 0, "position fully claimed");
        assertEq(address(prelaunch).balance, 0, "no ETH left behind");
    }

    function _deploy() internal returns (PrelaunchPoints prelaunch, MockLpETH lpETH, MockLpETHVault vault, LRToken lrt) {
        MockExchangeProxy exchange = new MockExchangeProxy();
        vm.deal(address(exchange), 100 ether);
        lrt = new LRToken();
        address[] memory allowed = new address[](1);
        allowed[0] = address(lrt);
        prelaunch = new PrelaunchPoints(address(exchange), WETH, allowed);
        lpETH = new MockLpETH();
        vault = new MockLpETHVault();
    }

    receive() external payable {}
}
