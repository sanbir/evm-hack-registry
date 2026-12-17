// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "./../interface.sol";

// Patch verification for the FAPEN (Father Pepe Inu) unstake drain, BSC, May 2023.
//
// The fix (patch/fix.diff): unstake() requires staked[msg.sender] >= amount and
// decrements that stake before paying the caller. stake() is what records a
// deposit. The 1% transfer-fee balance in balances[address(this)] is not a stake.
// The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/FatherPepeInu.sol) compiled with the on-chain contract's exact
// compiler settings; it is built by crypto-training's scripts/build-poc-patch.mjs
// and is the same code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2023-05-FAPEN_exp --match-path test/FAPEN_patch.sol -vv

interface IFAPEN is IERC20 {
    function unstake(uint256 amount) external;
    function stake(uint256 amount) external;
    function staked(address account) external view returns (uint256);
    function feeBuyer() external view returns (uint256);
    function feeSeller() external view returns (uint256);
}

contract FAPENPatchTest is Test {
    IFAPEN FAPEN = IFAPEN(0xf3F1aBae8BfeCA054B330C379794A7bf84988228);
    IERC20 WBNB = IERC20(0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c);
    Uni_Router_V2 Router = Uni_Router_V2(0x10ED43C718714eb63d5aA57B78B54704E256024E);
    address constant PAIR = 0x1d1043D07B842c97a948E51c50470FDc7A02B9da;

    uint256 constant TREASURY = 9_521_992_386_510_669;
    uint256 constant PROFIT = 2_042_256_597_375_684_021;
    string constant PATCHED_RUNTIME = "patch/runtime/0xf3f1abae8bfeca054b330c379794a7bf84988228.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 28_637_846);
        vm.label(address(FAPEN), "FAPEN");
        vm.label(address(WBNB), "WBNB");
        vm.label(address(Router), "Router");
        vm.label(PAIR, "FAPEN/WBNB Pair");
    }

    function _applyPatch() internal {
        vm.etch(address(FAPEN), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The DeFiHackLabs attack from test/FAPEN_exp.sol, same calls, same caller.
    function attack() external {
        FAPEN.unstake(FAPEN.balanceOf(address(FAPEN)));
        FAPEN.approve(address(Router), type(uint256).max);
        address[] memory path = new address[](2);
        path[0] = address(FAPEN);
        path[1] = address(WBNB);
        Router.swapExactTokensForETHSupportingFeeOnTransferTokens(
            FAPEN.balanceOf(address(this)), 0, path, address(this), block.timestamp
        );
    }

    receive() external payable {}

    /// Control: the unpatched unstake() pays the contract's fee treasury to any caller.
    function test_vulnerable_unstakeDrainsTreasury() public {
        deal(address(this), 0);
        uint256 pairBefore = WBNB.balanceOf(PAIR);
        assertEq(FAPEN.balanceOf(address(FAPEN)), TREASURY, "treasury at fork block");

        this.attack();

        emit log_named_decimal_uint("vulnerable: attacker BNB", address(this).balance, 18);
        emit log_named_decimal_uint("vulnerable: treasury FAPEN left", FAPEN.balanceOf(address(FAPEN)), 9);
        emit log_named_decimal_uint("vulnerable: pair WBNB lost", pairBefore - WBNB.balanceOf(PAIR), 18);
        assertEq(address(this).balance, PROFIT, "attacker BNB profit");
        assertEq(FAPEN.balanceOf(address(this)), 0, "attacker sold the drained FAPEN");
        assertLt(FAPEN.balanceOf(address(FAPEN)), TREASURY, "fee treasury was taken");
        assertLt(WBNB.balanceOf(PAIR), pairBefore, "pair paid the swap");
    }

    /// The patched contract: the same attack reverts and the treasury and the pair stay put.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        deal(address(this), 0);
        uint256 treasuryBefore = FAPEN.balanceOf(address(FAPEN));
        uint256 pairBefore = WBNB.balanceOf(PAIR);
        assertEq(treasuryBefore, TREASURY, "treasury at fork block");
        assertEq(FAPEN.staked(address(this)), 0, "attacker has no stake");

        vm.expectRevert(bytes("Not enough staked balance to unstake"));
        this.attack();

        emit log_named_decimal_uint("patched: attacker BNB", address(this).balance, 18);
        emit log_named_decimal_uint("patched: treasury FAPEN", FAPEN.balanceOf(address(FAPEN)), 9);
        emit log_named_decimal_uint("patched: pair WBNB", WBNB.balanceOf(PAIR), 18);
        assertEq(address(this).balance, 0, "attacker gained no BNB");
        assertEq(FAPEN.balanceOf(address(this)), 0, "attacker received no FAPEN");
        assertEq(FAPEN.balanceOf(address(FAPEN)), treasuryBefore, "fee treasury unchanged");
        assertEq(WBNB.balanceOf(PAIR), pairBefore, "pair untouched");
    }

    /// stake()/unstake() round-trip a real deposit, and a transfer fee is not withdrawable.
    function test_patched_stakeUnstakeAndTransferStillWork() public {
        _applyPatch();
        address ownerBefore = FAPEN.owner();
        uint256 feeBuyerBefore = FAPEN.feeBuyer();
        uint256 feeSellerBefore = FAPEN.feeSeller();
        uint256 treasuryBefore = FAPEN.balanceOf(address(FAPEN));
        emit log_named_uint("feeBuyer", feeBuyerBefore);
        emit log_named_uint("feeSeller", feeSellerBefore);
        emit log_named_address("owner", ownerBefore);
        // At the fork block ownership was renounced and feeSeller is 0.
        // transferFrom still charges feeBuyer, which is 1.
        assertEq(ownerBefore, address(0), "ownership was renounced");
        assertEq(feeBuyerBefore, 1, "buyer fee is 1%");
        assertEq(feeSellerBefore, 0, "seller fee was set to 0");

        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        uint256 amount = 100_000 * 1e9;
        deal(address(FAPEN), alice, amount);

        vm.prank(bob);
        vm.expectRevert(bytes("Not enough staked balance to unstake"));
        FAPEN.unstake(treasuryBefore);
        assertEq(FAPEN.balanceOf(address(FAPEN)), treasuryBefore, "stranger did not take the fees");
        assertEq(FAPEN.balanceOf(bob), 0);

        vm.startPrank(alice);
        FAPEN.stake(amount / 2);
        assertEq(FAPEN.staked(alice), amount / 2, "stake recorded");
        assertEq(FAPEN.balanceOf(alice), amount / 2, "staked tokens left alice");
        assertEq(FAPEN.balanceOf(address(FAPEN)), treasuryBefore + amount / 2, "stake sits in the contract");

        vm.expectRevert(bytes("Not enough staked balance to unstake"));
        FAPEN.unstake(treasuryBefore);
        FAPEN.unstake(amount / 2);
        assertEq(FAPEN.staked(alice), 0, "stake cleared");
        assertEq(FAPEN.balanceOf(alice), amount, "alice got her deposit back");
        assertEq(FAPEN.balanceOf(address(FAPEN)), treasuryBefore, "fees still in the contract");
        vm.stopPrank();

        // transferFrom charges feeBuyer (1%). The fee lands in the contract and is not a stake.
        uint256 sendAmt = 10_000 * 1e9;
        uint256 fee = (sendAmt * feeBuyerBefore) / 100;
        vm.startPrank(alice);
        FAPEN.approve(alice, sendAmt);
        assertTrue(FAPEN.transferFrom(alice, bob, sendAmt));
        vm.stopPrank();

        assertEq(FAPEN.balanceOf(bob), sendAmt - fee, "bob received the transfer minus the 1% buyer fee");
        assertEq(FAPEN.balanceOf(alice), amount - sendAmt, "alice paid the full amount");
        assertEq(FAPEN.balanceOf(address(FAPEN)), treasuryBefore + fee, "fee accrued to the contract");
        assertEq(FAPEN.staked(bob), 0, "a transfer is not a stake");
        assertEq(FAPEN.staked(alice), 0, "the fee was not recorded as alice's stake");

        vm.prank(bob);
        vm.expectRevert(bytes("Not enough staked balance to unstake"));
        FAPEN.unstake(fee);
        assertEq(FAPEN.balanceOf(address(FAPEN)), treasuryBefore + fee, "the fee is not withdrawable");
        assertEq(FAPEN.feeBuyer(), feeBuyerBefore, "buyer fee slot unchanged");
        assertEq(FAPEN.feeSeller(), feeSellerBefore, "seller fee slot unchanged");
        assertEq(FAPEN.owner(), ownerBefore, "owner slot unchanged");
    }
}
