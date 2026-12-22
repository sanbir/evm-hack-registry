// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Licredity.seize reverts with
// CannotSeizeRegisteredPosition() when the position was already touched (registered) in
// the current unlock, the fix Licredity shipped in licredity-v1-core commit e9490bb.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the
// attack it runs.
import "../patch/src/test/62347-proxy-based-self-liquidation-creates-bad-debt-for-lenders-cy.sol";

// Patch verification for finding 62347 (proxy-based self-liquidation in Licredity.seize).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62347-proxy-based-self-liquidation-creates-bad-debt-for-lenders-cy_exp.sol.
//
// Run offline: forge test --offline -vv

/// @dev An honest borrower: opens a position, deposits collateral and borrows inside unlock,
///      staying healthy.
contract HonestBorrower is IUnlockCallback {
    Licredity public lic;
    MockToken public token;
    uint256 public positionId;
    uint256 internal borrowAmount;

    constructor(Licredity _lic, MockToken _token) {
        lic = _lic;
        token = _token;
    }

    function openAndBorrow(uint256 collateral, uint256 borrow) external {
        borrowAmount = borrow;
        positionId = lic.open();
        token.approve(address(lic), collateral);
        lic.depositFungible(positionId, collateral);
        lic.unlock(abi.encode(positionId));
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        uint256 id = abi.decode(data, (uint256));
        // borrowed debt fungible goes to the borrower's wallet, not into the position
        lic.increaseDebtShare(id, borrowAmount, address(this));
        return new bytes(0);
    }
}

/// @dev A third-party liquidator: seizes an underwater position as the first operation of
///      its own unlock.
contract Liquidator is IUnlockCallback {
    Licredity public lic;

    constructor(Licredity _lic) {
        lic = _lic;
    }

    function liquidate(uint256 positionId) external {
        lic.unlock(abi.encode(positionId));
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        uint256 id = abi.decode(data, (uint256));
        lic.seize(id, address(this));
        return new bytes(0);
    }
}

contract ProxySelfLiquidationPatchTest is Test {
    bytes4 constant CANNOT_SEIZE_REGISTERED = 0x4c2e8700; // CannotSeizeRegisteredPosition()
    uint256 constant POSITIONS_SLOT = 0; // Licredity.positions (token is immutable)

    /// Same attack, patched Licredity: the proxy's seize runs after the owner's borrow
    /// registered the position in this unlock, so it reverts and the whole unlock (borrow
    /// included) is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MockToken token = exploit.token();
        Licredity lic = exploit.lic();
        AttackerRouter router = exploit.router();
        address lender = address(exploit.lender());

        assertEq(token.balanceOf(address(lic)), 10 ether, "setup: pool holds 10");
        assertEq(token.balanceOf(address(router)), 0.5 ether, "setup: attacker stake 0.5");

        vm.expectRevert(abi.encodeWithSelector(CANNOT_SEIZE_REGISTERED));
        exploit.run();

        // No top-up was minted and nothing left the pool: the lender stays fully backed.
        assertEq(token.balanceOf(address(lic)), 10 ether, "pool still holds 10");
        assertEq(lic.balanceOf(lender), 10 ether, "lender claim 10");
        assertEq(lic.totalSupply(), 10 ether, "no unbacked debt fungible minted");
        assertEq(lic.totalDebt(), 0, "no debt or top-up booked");
        assertEq(token.balanceOf(address(router)), 0.5 ether, "attacker keeps only its 0.5");
        emit log_named_decimal_uint("pool token after blocked attack", token.balanceOf(address(lic)), 18);
        emit log_named_decimal_uint("attacker token after blocked attack", token.balanceOf(address(router)), 18);
    }

    /// Liquidation still works: a position that went underwater in an earlier transaction
    /// (a price drop, simulated here because the reduced model has no oracle) is seized by a
    /// third party as the first operation of its unlock, gets the top-up, and changes owner.
    function test_patched_liquidatorSeizesUnderwaterPosition() public {
        MockToken token = new MockToken();
        Licredity lic = new Licredity(token);
        HonestBorrower borrower = new HonestBorrower(lic, token);
        Liquidator liquidator = new Liquidator(lic);

        token.mint(address(borrower), 1 ether);
        borrower.openAndBorrow(1 ether, 0.8 ether);
        uint256 id = borrower.positionId();
        assertEq(lic.balanceOf(address(borrower)), 0.8 ether, "borrow paid out");
        assertEq(lic.ownerOf(id), address(borrower), "borrower owns the position");

        // price drop: the 1.0 token collateral is now worth 0.5 (debt 0.8 -> underwater)
        bytes32 base = keccak256(abi.encode(id, POSITIONS_SLOT));
        vm.store(address(lic), bytes32(uint256(base) + 1), bytes32(uint256(0.5 ether)));

        liquidator.liquidate(id);

        (address owner,, uint256 dfCollateral, uint256 debt) = lic.positions(id);
        assertEq(owner, address(liquidator), "liquidator now owns the position");
        assertEq(dfCollateral, 0.6 ether, "top-up 2 x (0.8 - 0.5)");
        assertEq(debt, 0.8 ether, "debt unchanged");
    }

    /// Borrowing inside unlock still works, and a healthy position still cannot be seized
    /// by anyone (the PositionIsHealthy check is unchanged).
    function test_patched_borrowWorksAndHealthyPositionNotSeizable() public {
        MockToken token = new MockToken();
        Licredity lic = new Licredity(token);
        HonestBorrower borrower = new HonestBorrower(lic, token);

        token.mint(address(borrower), 1 ether);
        borrower.openAndBorrow(1 ether, 0.5 ether);
        uint256 id = borrower.positionId();
        assertEq(lic.totalDebt(), 0.5 ether, "debt booked");
        assertTrue(lic.locked(), "unlock completed");

        // a fresh unlock can seize only unhealthy positions: this one is healthy
        Liquidator liquidator = new Liquidator(lic);
        vm.expectRevert(bytes4(0x4051037a)); // PositionIsHealthy()
        liquidator.liquidate(id);
        assertEq(lic.ownerOf(id), address(borrower), "healthy position not seizable");
    }
}
