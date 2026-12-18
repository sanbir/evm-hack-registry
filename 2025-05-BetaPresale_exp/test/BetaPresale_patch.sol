// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
// Reuses the PoC's attack contracts (BetaPresaleAttack -> BetaPresaleFlashBorrower ->
// 70 x BetaDepositCycler), addresses and interfaces unchanged.
import "./BetaPresale_exp.sol";

// Patch verification for the Beta (BETA) presale drain (May 2025).
//
// The fix (patch/fix.diff): PresaleBEP20.set(address) gets the onlyOwner modifier the
// contract already inherits from Ownable (and uses on recoverBEP20). Nothing else changes.
// The patched runtime in patch/runtime/<address>.hex is the patched source (patch/src/...)
// compiled with the on-chain contract's exact compiler settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2025-05-BetaPresale_exp --match-path test/BetaPresale_patch.sol -vv

interface IPresaleView {
    function owner() external view returns (address);
    function withdrawAddress() external view returns (address);
    function deposits(address) external view returns (uint256);
    function totalDepositedEthBalance() external view returns (uint256);
    function set(address payable withdrawAddress) external;
    function deposit() external payable;
}

interface ISupply {
    function totalSupply() external view returns (uint256);
}

contract BetaPresalePatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x760c2aaa22220f24b9343b2a91a62dd664953853.hex";
    // Real PresaleBEP20 owner (Ownable._owner, slot 0) at the fork block, read with
    // eth_getStorageAt on a BSC archive node. The vulnerable run never reads slot 0, so the
    // sparse anvil_state.json lacks it; the Playground's patched run sets the same value
    // (patch.json storageOverrides).
    address constant PRESALE_OWNER = 0xD54A14aD4EDc542709504a8F8E6B790843b2a664;
    address constant ORIGINAL_WITHDRAW = 0xF45EF407BE87ac06f5277D8D3F3585d16DA608D5;
    IPresaleView constant P = IPresaleView(PRESALE);
    // anvil_state.json already holds code at this test contract's first CREATE address
    // (the PoC's own testExploit hits CreateCollision), so the attack is deployed with CREATE2.
    bytes32 constant ATTACK_SALT = keccak256("BetaPresale_patch");

    address private profitReceiver;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 49_951_833);
        vm.store(PRESALE, bytes32(uint256(0)), bytes32(uint256(uint160(PRESALE_OWNER))));
        profitReceiver = makeAddr("profitReceiver");
        vm.label(PRESALE, "PresaleBEP20");
        vm.label(BETA, "BETA");
        vm.label(DODO_POOL, "DODO Pool");
    }

    function _applyPatch() internal {
        vm.etch(PRESALE, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: on the original code the attack mints ~477k BETA for free and sells it.
    function test_vulnerable_exploitMintsAndDumpsBeta() public {
        uint256 supplyBefore = ISupply(BETA).totalSupply();
        new BetaPresaleAttack{salt: ATTACK_SALT}(profitReceiver);
        uint256 wbnbProfit = ITokenLike(WBNB_TOKEN).balanceOf(profitReceiver);
        uint256 busdProfit = ITokenLike(BUSD_TOKEN).balanceOf(profitReceiver);
        uint256 minted = ISupply(BETA).totalSupply() - supplyBefore;
        emit log_named_decimal_uint("vulnerable: BETA minted", minted, 18);
        emit log_named_decimal_uint("vulnerable: attacker WBNB profit", wbnbProfit, 18);
        emit log_named_decimal_uint("vulnerable: attacker BUSD profit", busdProfit, 18);
        assertEq(wbnbProfit, 1_921_686_798_824_852_706);
        assertEq(busdProfit, 46_474_821_659_738_262_175);
        assertGt(minted, 477_000 ether, "70 deposits minted for free");
    }

    /// The patched contract: the same attack reverts at set(); nothing is minted or paid out.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 supplyBefore = ISupply(BETA).totalSupply();
        uint256 dodoBefore = ITokenLike(WBNB_TOKEN).balanceOf(DODO_POOL);
        uint256 depositedBefore = P.totalDepositedEthBalance();

        vm.expectRevert(bytes("Ownable: caller is not the owner"));
        new BetaPresaleAttack{salt: ATTACK_SALT}(profitReceiver);

        emit log_named_decimal_uint("patched: attacker WBNB", ITokenLike(WBNB_TOKEN).balanceOf(profitReceiver), 18);
        emit log_named_decimal_uint("patched: attacker BUSD", ITokenLike(BUSD_TOKEN).balanceOf(profitReceiver), 18);
        emit log_named_decimal_uint("patched: BETA supply change", ISupply(BETA).totalSupply() - supplyBefore, 18);
        assertEq(ITokenLike(WBNB_TOKEN).balanceOf(profitReceiver), 0, "no WBNB profit");
        assertEq(ITokenLike(BUSD_TOKEN).balanceOf(profitReceiver), 0, "no BUSD profit");
        assertEq(ISupply(BETA).totalSupply(), supplyBefore, "no BETA minted");
        assertEq(P.withdrawAddress(), ORIGINAL_WITHDRAW, "withdrawAddress not hijacked");
        assertEq(P.totalDepositedEthBalance(), depositedBefore, "no deposits recorded");
        assertEq(ITokenLike(WBNB_TOKEN).balanceOf(DODO_POOL), dodoBefore, "DODO pool untouched");
    }

    /// The patch keeps the presale working: a buyer's BNB reaches the real withdrawAddress,
    /// the buyer gets its BETA, and only the owner can move the withdrawal address.
    function test_patched_depositAndOwnerSetStillWork() public {
        _applyPatch();
        address alice = makeAddr("alice");
        vm.deal(alice, 2 ether);

        uint256 withdrawBefore = ORIGINAL_WITHDRAW.balance;
        vm.prank(alice);
        P.deposit{value: 1 ether}();
        uint256 expectedBeta = uint256(1 ether) * 1e18 / 0.0146627 ether;
        assertEq(ITokenLike(BETA).balanceOf(alice), expectedBeta, "alice minted ~68.2 BETA");
        assertEq(ORIGINAL_WITHDRAW.balance, withdrawBefore + 1 ether, "BNB reached the presale's withdrawAddress");
        assertEq(P.deposits(alice), 1 ether);

        // A non-owner cannot redirect the proceeds.
        vm.prank(alice);
        vm.expectRevert(bytes("Ownable: caller is not the owner"));
        P.set(payable(alice));
        assertEq(P.withdrawAddress(), ORIGINAL_WITHDRAW);

        // The owner still can, and later deposits follow the new address.
        address payable treasury = payable(makeAddr("treasury"));
        vm.prank(PRESALE_OWNER);
        P.set(treasury);
        assertEq(P.withdrawAddress(), treasury);
        vm.prank(alice);
        P.deposit{value: 1 ether}();
        assertEq(treasury.balance, 1 ether, "owner-set treasury receives the next deposit");
        assertEq(alice.balance, 0, "alice paid for both purchases");
        emit log_named_decimal_uint("patched: alice BETA after 2 BNB", ITokenLike(BETA).balanceOf(alice), 18);
    }
}
