// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched BigBang: `_repay` spends `allowanceBorrow` in the elastic asset amount
// that `yieldBox.withdraw` pulls, not in the debt part. The Exploit contract and
// its `run()` are otherwise the original attack.
import "../patch/src/test/27534-h-44-bigbangrepay-and-singularityrepay-spend-more-than-allow.sol";

// Patch verification for Code4rena H-44 (BigBang.repay / Singularity.repay).
// The control (the overspend happens on the original code) is the PoC's own test,
// test/27534-h-44-bigbangrepay-and-singularityrepay-spend-more-than-allow_exp.sol.
//
// Run offline: forge test --offline -vv
contract BigBangRepayPatchTest is Test {
    uint256 internal constant PART = 1 ether;
    uint256 internal constant BASE = 10 ether;
    uint256 internal constant ELASTIC = 10 ether + 136987569097987;

    struct Env {
        MockERC20 token;
        MockYieldBox yb;
        BigBang market;
        VictimHelper granter;
    }

    function _owed(uint256 part, uint256 elastic, uint256 base) internal pure returns (uint256 amount) {
        amount = (part * elastic) / base;
        if ((amount * base) / elastic < part) amount += 1;
    }

    function _env(uint256 base, uint256 elastic, uint256 fund) internal returns (Env memory e) {
        e.token = new MockERC20();
        e.yb = new MockYieldBox(e.token);
        e.market = new BigBang(e.yb);
        e.granter = new VictimHelper();
        e.token.mint(address(this), fund);
        e.token.approve(address(e.yb), type(uint256).max);
        e.yb.deposit(address(this), address(e.granter), fund);
        e.granter.approveYB(e.yb, address(e.market));
        e.market.seedBorrow(address(this), base, elastic);
    }

    function _assertAttackState(Exploit exp) internal view {
        address granter = address(exp.victim());
        assertEq(exp.yieldBox().balanceOf(granter), 5 ether, "granter balance");
        assertEq(exp.market().allowanceBorrow(granter, address(exp)), exp.ALLOWED_PART(), "allowance");
        assertEq(exp.market().userBorrowPart(address(exp)), 10 ether, "debt");
        (uint256 elastic, uint256 base) = exp.market().totalBorrow();
        assertEq(elastic, ELASTIC, "elastic");
        assertEq(base, BASE, "base");
        assertEq(exp.pulled(), 0, "pulled");
        assertEq(exp.overspend(), 0, "overspend");
    }

    /// Same attack, patched market: repay reverts with `borrow allow`. The victim's
    /// 5e18 YieldBox balance, the 1e18 allowance and the 10e18 debt stay put.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        _assertAttackState(exp);

        vm.expectRevert(abi.encodeWithSignature("Error(string)", "borrow allow"));
        exp.run();

        _assertAttackState(exp);
        console2.log("blocked balance", exp.yieldBox().balanceOf(address(exp.victim())));
        console2.log("blocked allowance", exp.ALLOWED_PART());
        console2.log("blocked debt", exp.market().userBorrowPart(address(exp)));
    }

    /// Approved for `part` only, the spender cannot repay once the elastic pull is larger.
    /// Balances, allowance and debt are unchanged.
    function test_patched_partAllowanceCannotCoverInterest() public {
        Env memory e = _env(BASE, ELASTIC, 5 ether);
        uint256 owed = _owed(PART, ELASTIC, BASE);
        assertGt(owed, PART, "interest makes the pull larger than part");
        e.granter.approveBorrow(e.market, address(this), PART);

        vm.expectRevert(abi.encodeWithSignature("Error(string)", "borrow allow"));
        e.market.repay(address(e.granter), address(this), false, PART);

        assertEq(e.yb.balanceOf(address(e.granter)), 5 ether, "nothing pulled");
        assertEq(e.market.allowanceBorrow(address(e.granter), address(this)), PART, "allowance kept");
        assertEq(e.market.userBorrowPart(address(this)), BASE, "debt kept");
        (uint256 elastic, uint256 base) = e.market.totalBorrow();
        assertEq(elastic, ELASTIC, "elastic kept");
        assertEq(base, BASE, "base kept");
        console2.log("refused pull", owed);
    }

    /// Approving the elastic amount lets the spender repay. The pull, the allowance
    /// spend and the debt reduction all use that amount (debt falls by `part`).
    function test_patched_elasticAllowanceRepays() public {
        Env memory e = _env(BASE, ELASTIC, 5 ether);
        uint256 owed = _owed(PART, ELASTIC, BASE);
        e.granter.approveBorrow(e.market, address(this), owed);

        uint256 got = e.market.repay(address(e.granter), address(this), false, PART);

        assertEq(got, owed, "pulls the elastic amount");
        assertEq(e.yb.balanceOf(address(e.granter)), 5 ether - owed, "yieldbox spent the elastic amount");
        assertEq(e.market.allowanceBorrow(address(e.granter), address(this)), 0, "allowance consumed");
        assertEq(e.market.userBorrowPart(address(this)), BASE - PART, "debt reduced by part");
        (uint256 elastic, uint256 base) = e.market.totalBorrow();
        assertEq(base, BASE - PART, "base reduced by part");
        assertEq(elastic, ELASTIC - owed, "elastic reduced by the pull");
        assertEq(e.token.balanceOf(address(e.market)), owed, "market received the asset");
        console2.log("elastic pull", got);
        console2.log("over part", got - PART);
    }

    /// An unlimited approval still repays the elastic amount and is not decremented.
    function test_patched_maxAllowanceStaysUnlimited() public {
        Env memory e = _env(BASE, ELASTIC, 5 ether);
        e.granter.approveBorrow(e.market, address(this), type(uint256).max);

        uint256 got = e.market.repay(address(e.granter), address(this), false, PART);

        assertEq(got, _owed(PART, ELASTIC, BASE), "max approval pulls the elastic amount");
        assertEq(e.yb.balanceOf(address(e.granter)), 5 ether - got, "yieldbox");
        assertEq(
            e.market.allowanceBorrow(address(e.granter), address(this)),
            type(uint256).max,
            "unlimited allowance is not decremented"
        );
        assertEq(e.market.userBorrowPart(address(this)), BASE - PART, "debt");
        console2.log("max repay", got);
    }

    /// The debtor repays without any allowance and still pays the elastic amount.
    function test_patched_selfRepayNeedsNoAllowance() public {
        MockERC20 token = new MockERC20();
        MockYieldBox yb = new MockYieldBox(token);
        BigBang market = new BigBang(yb);
        token.mint(address(this), 5 ether);
        token.approve(address(yb), type(uint256).max);
        yb.deposit(address(this), address(this), 5 ether);
        yb.setApprovalForAll(address(market), true);
        market.seedBorrow(address(this), BASE, ELASTIC);
        assertEq(market.allowanceBorrow(address(this), address(this)), 0, "debtor has no allowance");

        uint256 got = market.repay(address(this), address(this), false, PART);

        assertEq(got, _owed(PART, ELASTIC, BASE), "debtor pays the elastic amount");
        assertEq(yb.balanceOf(address(this)), 5 ether - got, "own yieldbox balance");
        assertEq(market.userBorrowPart(address(this)), BASE - PART, "debt reduced by part");
        assertEq(token.balanceOf(address(market)), got, "market received the asset");
        console2.log("self repay", got);
    }

    /// With no interest, elastic equals base, so an allowance of `part` pulls exactly `part`.
    function test_patched_parAllowancePullsPart() public {
        Env memory e = _env(PART, PART, PART);
        e.granter.approveBorrow(e.market, address(this), PART);

        uint256 got = e.market.repay(address(e.granter), address(this), false, PART);

        assertEq(got, PART, "no interest: pull equals part");
        assertEq(e.yb.balanceOf(address(e.granter)), 0, "spent exactly the allowance");
        assertEq(e.market.allowanceBorrow(address(e.granter), address(this)), 0, "allowance consumed");
        assertEq(e.market.userBorrowPart(address(this)), 0, "debt cleared");
        (uint256 elastic, uint256 base) = e.market.totalBorrow();
        assertEq(elastic, 0, "elastic cleared");
        assertEq(base, 0, "base cleared");
        console2.log("par repay", got);
    }
}
