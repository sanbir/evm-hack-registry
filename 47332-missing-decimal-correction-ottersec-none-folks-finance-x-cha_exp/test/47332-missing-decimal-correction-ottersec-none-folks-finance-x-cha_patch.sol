// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Pool.valueOf divides the
// price product by 10**decimals of the token (USD value with 18 decimals), and
// Pool.borrow compares the USD value of the requested USDC with the capacity, as in
// Folks Finance's shipped pricing (MathUtils.calcAssetDollarValue). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/47332-missing-decimal-correction-ottersec-none-folks-finance-x-cha.sol";

// Patch verification for finding 47332 (collateral and debt priced without decimals).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/47332-missing-decimal-correction-ottersec-none-folks-finance-x-cha_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding47332PatchTest is Test {
    /// Same attack, patched Pool: borrowing 4e17 atomic USDC (4e11 USDC, $4e11) against
    /// a $0.40 capacity fails the cap check, so the lenders' cash stays in the pool.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Pool pool = e.pool();
        Token usdc = e.usdc();
        Token dai = e.dai();

        vm.expectRevert(bytes("cap"));
        e.run();

        // Rolled back: nothing borrowed, the pool keeps every unit of lender cash.
        assertEq(usdc.balanceOf(address(pool)), 4e17, "lender cash intact");
        assertEq(usdc.balanceOf(address(e)), 0, "borrower got nothing");
        assertEq(dai.balanceOf(address(e)), 1e18, "DAI deposit rolled back");
        assertEq(e.borrowed(), 0, "no borrow recorded");

        // What the patched Pool says about the attack's numbers.
        assertEq(pool.valueOf(address(dai), 1e18), 1e18, "1 DAI is $1.00 (18dp)");
        assertEq(pool.valueOf(address(usdc), 4e17), 4e29, "4e11 USDC is $4e11 (18dp)");
        console2.log("value of the attempted borrow (18dp USD)", pool.valueOf(address(usdc), 4e17));
    }

    /// An honest borrower can still draw the full, decimal-correct 40%: 0.4 USDC against
    /// 1 DAI, and not one atomic unit more.
    function test_patched_borrowUpToFairCapacity() public {
        Token dai = new Token(18);
        Token usdc = new Token(6);
        Pool pool = new Pool(address(dai), address(usdc));
        dai.mint(address(this), 1e18);
        usdc.mint(address(pool), 4e17);
        dai.approve(address(pool), 1e18);
        pool.depositCollateral(1e18);

        assertEq(pool.borrowCapacity(address(this)), 0.4e18, "capacity is $0.40 (18dp)");
        assertEq(pool.fairCapacity(address(this)), 4e5, "fair cap 0.4 USDC");
        assertEq(pool.valueOf(address(usdc), 1e6), 1e18, "1 USDC is $1.00 (18dp)");

        vm.expectRevert(bytes("cap"));
        pool.borrow(4e5 + 1);

        pool.borrow(4e5);
        assertEq(usdc.balanceOf(address(this)), 4e5, "borrowed 0.4 USDC");
        assertEq(usdc.balanceOf(address(pool)), 4e17 - 4e5, "rest of the cash stays");
        console2.log("honest borrow (atomic USDC)", usdc.balanceOf(address(this)));
    }
}
