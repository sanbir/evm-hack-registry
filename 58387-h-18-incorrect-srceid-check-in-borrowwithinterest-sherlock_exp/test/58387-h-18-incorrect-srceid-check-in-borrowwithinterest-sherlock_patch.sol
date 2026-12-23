// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LendStorage.borrowWithInterest
// filters the source chain's cross-chain borrows by `destEid == currentEid` instead of
// `srcEid == currentEid`. The only other change is in the Exploit's liquidation call:
// it seizes to the Liquidator instead of the kept-funds sink, so the sink measures only
// what the borrower kept. The attack steps are the same.
import "../patch/src/test/58387-h-18-incorrect-srceid-check-in-borrowwithinterest-sherlock.sol";

// Patch verification for finding 58387 (LEND H-18, wrong endpoint-id field in
// borrowWithInterest). The control (the attack succeeds on the original code) is the
// PoC's own test, test/58387-h-18-incorrect-srceid-check-in-borrowwithinterest-sherlock_exp.sol.
//
// Run offline: forge test --offline -vv
contract LendSrcEidCheckPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    uint256 internal constant CHAIN_A = 1; // current (source) chain
    uint256 internal constant CHAIN_B = 2; // destination chain
    uint256 internal constant PRINCIPAL = 1_000e18;
    uint256 internal constant INDEX = 1e18;

    /// Same attack, patched LendStorage: the 1,000-token cross-chain borrow is reported,
    /// so the liquidator seizes the borrower's principal instead of skipping it, and the
    /// kept-funds sink receives nothing.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        // run() deploys Token first (the Exploit's CREATE nonce 1).
        address tokenAddr = vm.computeCreateAddress(address(exp), 1);
        // ... and the Liquidator last (nonce 4).
        address liquidatorAddr = vm.computeCreateAddress(address(exp), 4);

        // The liquidation must fire: Liquidator pulls the full debt from the borrower.
        vm.expectCall(tokenAddr, abi.encodeCall(Token.transferFrom, (address(exp), liquidatorAddr, PRINCIPAL)));
        exp.run();

        LendStorage store = exp.store();
        Token token = exp.token();
        assertEq(address(token), tokenAddr, "token address");
        assertEq(address(exp.liquidator()), liquidatorAddr, "liquidator address");

        uint256 reportedDebt = store.borrowWithInterest(address(exp), address(exp.lToken()));
        uint256 attackerKept = token.balanceOf(address(exp));

        emit log_named_uint("real cross-chain debt (principal) ", PRINCIPAL);
        emit log_named_uint("borrowWithInterest reported debt  ", reportedDebt);
        emit log_named_uint("principal left with the borrower  ", attackerKept);
        emit log_named_uint("seized by the liquidator          ", token.balanceOf(liquidatorAddr));
        emit log_named_uint("kept-funds sink (measured profit) ", token.balanceOf(SINK));

        // The debt is visible again ...
        assertEq(reportedDebt, PRINCIPAL, "patched: real debt must be reported");
        // ... so the liquidation seized the principal: the borrower keeps nothing.
        assertEq(attackerKept, 0, "patched: borrower must not keep the principal");
        assertEq(token.balanceOf(liquidatorAddr), PRINCIPAL, "liquidator seized the principal");
        assertEq(token.balanceOf(SINK), 0, "patched: nothing reaches the kept-funds sink");
    }

    /// Functionality: an honest liquidation of an underwater cross-chain borrower works,
    /// and the reported debt includes the accrued interest (index 1.1 / 1.0).
    function test_patched_liquidatesUnderwaterBorrowerWithInterest() public {
        address borrower = makeAddr("borrower");
        address liquidatorReceiver = makeAddr("liquidatorReceiver");

        Token token = new Token();
        LToken lToken = new LToken(1.1e18); // interest has accrued since the borrow
        LendStorage store = new LendStorage();
        Liquidator liquidator = new Liquidator(store, token);
        store.setCurrentEid(CHAIN_A);
        store.setLTokenToUnderlying(address(lToken), address(token));
        store.pushCrossChainBorrow(
            borrower,
            address(token),
            LendStorage.Borrow({
                srcEid: CHAIN_B,
                destEid: CHAIN_A,
                principle: PRINCIPAL,
                borrowIndex: INDEX,
                borrowedlToken: address(lToken),
                srcToken: address(token)
            })
        );
        token.mint(borrower, 1_100e18);

        assertEq(store.borrowWithInterest(borrower, address(lToken)), 1_100e18, "principal + 10% interest");
        assertTrue(liquidator.tryLiquidate(borrower, address(lToken), liquidatorReceiver), "liquidation performed");
        assertEq(token.balanceOf(liquidatorReceiver), 1_100e18, "debt seized");
        assertEq(token.balanceOf(borrower), 0, "borrower cleared");
    }

    /// Functionality: records that do not belong to this chain are still excluded, and an
    /// account without cross-chain debt still reads 0 and is not liquidated.
    function test_patched_otherChainRecordsAndHealthyAccountsUnaffected() public {
        address borrower = makeAddr("borrower");
        address healthy = makeAddr("healthy");

        Token token = new Token();
        LToken lToken = new LToken(INDEX);
        LendStorage store = new LendStorage();
        Liquidator liquidator = new Liquidator(store, token);
        store.setCurrentEid(CHAIN_A);
        store.setLTokenToUnderlying(address(lToken), address(token));

        // A record whose destination is another chain (not stored for this chain).
        store.pushCrossChainBorrow(
            borrower,
            address(token),
            LendStorage.Borrow({
                srcEid: CHAIN_A,
                destEid: CHAIN_B,
                principle: PRINCIPAL,
                borrowIndex: INDEX,
                borrowedlToken: address(lToken),
                srcToken: address(token)
            })
        );
        // ... and a real one for this chain: only this one counts.
        store.pushCrossChainBorrow(
            borrower,
            address(token),
            LendStorage.Borrow({
                srcEid: CHAIN_B,
                destEid: CHAIN_A,
                principle: 250e18,
                borrowIndex: INDEX,
                borrowedlToken: address(lToken),
                srcToken: address(token)
            })
        );

        assertEq(store.borrowWithInterest(borrower, address(lToken)), 250e18, "only this chain's record");
        assertEq(store.borrowWithInterest(healthy, address(lToken)), 0, "no debt, no record");
        assertFalse(liquidator.tryLiquidate(healthy, address(lToken), SINK), "healthy account not liquidated");
    }
}
