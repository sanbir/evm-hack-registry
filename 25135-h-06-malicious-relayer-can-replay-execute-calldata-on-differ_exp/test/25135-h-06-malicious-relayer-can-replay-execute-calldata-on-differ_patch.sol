// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// Patched BridgeFacet: execute requires CallParams.destinationDomain == domain
// before the transfer is marked spent or liquidity is sent (Connext bc241f8).
// BridgeFacetFixed in this file is unchanged. The control is the PoC's own
// test_same_transfer_pays_both_domains on the original BridgeFacet.
import {
    Exploit,
    Erc20,
    TokenRegistry,
    BridgeFacet,
    ExecuteArgs,
    CallParams
} from "../patch/src/test/25135-h-06-malicious-relayer-can-replay-execute-calldata-on-differ.sol";

contract PoC_25135_CrossDomainExecuteReplay_Patch is Test {
    uint256 internal constant AMOUNT = 1000 ether;
    address internal constant O_USDC = address(0x111111111111111111111111111111111111000a);
    address internal constant POS_USDC = address(0x111111111111111111111111111111111111000B);

    /// Same Exploit.run() against the patched facet. The second domain reverts,
    /// and the whole call rolls back, so neither facet pays.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        Erc20 usdc = exp.usdc();

        assertEq(usdc.balanceOf(address(exp.optimism())), AMOUNT, "setup: optimism liquidity");
        assertEq(usdc.balanceOf(address(exp.polygon())), AMOUNT, "setup: polygon liquidity");
        assertEq(usdc.balanceOf(address(exp)), 0, "setup: recipient empty");

        vm.expectRevert(bytes("domain"));
        exp.run();

        assertEq(usdc.balanceOf(address(exp)), 0, "recipient unpaid");
        assertEq(exp.optimism().paidOut(), 0, "optimism payout rolled back");
        assertEq(exp.polygon().paidOut(), 0, "polygon unpaid");
        assertEq(usdc.balanceOf(address(exp.optimism())), AMOUNT, "optimism liquidity intact");
        assertEq(usdc.balanceOf(address(exp.polygon())), AMOUNT, "polygon liquidity intact");
        emit log_named_uint("recipient USDC", usdc.balanceOf(address(exp)));
        emit log_named_uint("optimism USDC", usdc.balanceOf(address(exp.optimism())));
        emit log_named_uint("polygon USDC", usdc.balanceOf(address(exp.polygon())));
    }

    /// The destination domain still pays once. A repeat on that domain is still
    /// a same-domain replay, and the other domain pays nothing.
    function test_patched_destinationPaysOnce() public {
        Erc20 usdc = new Erc20("USDC");
        TokenRegistry registry = new TokenRegistry();
        BridgeFacet optimism = new BridgeFacet(registry, usdc, 10);
        BridgeFacet polygon = new BridgeFacet(registry, usdc, 137);
        registry.register(O_USDC);
        registry.register(POS_USDC);
        usdc.mint(address(optimism), AMOUNT);
        usdc.mint(address(polygon), AMOUNT);

        ExecuteArgs memory args = ExecuteArgs({
            params: CallParams({destinationDomain: 10, recipient: address(this), pathLength: 1}),
            local: O_USDC,
            routers: new address[](1),
            routerSignatures: new bytes32[](1),
            amount: AMOUNT,
            nonce: 7,
            originSender: address(this)
        });
        (uint32 tokenDomain, bytes32 tokenId) = registry.getTokenId(args.local);
        args.routerSignatures[0] = keccak256(
            abi.encode(
                args.params.destinationDomain,
                args.params.recipient,
                args.params.pathLength,
                args.amount,
                args.nonce,
                tokenId,
                tokenDomain,
                args.originSender
            )
        );

        optimism.execute(args);
        assertEq(usdc.balanceOf(address(this)), AMOUNT, "destination paid 1000");
        assertEq(optimism.paidOut(), AMOUNT, "optimism paidOut");
        assertEq(usdc.balanceOf(address(optimism)), 0, "optimism liquidity spent");

        vm.expectRevert(bytes("replayed"));
        optimism.execute(args);
        assertEq(usdc.balanceOf(address(this)), AMOUNT, "replay did not pay again");

        args.local = POS_USDC;
        vm.expectRevert(bytes("domain"));
        polygon.execute(args);
        assertEq(polygon.paidOut(), 0, "polygon unpaid");
        assertEq(usdc.balanceOf(address(polygon)), AMOUNT, "polygon liquidity intact");
        emit log_named_uint("recipient USDC", usdc.balanceOf(address(this)));
        emit log_named_uint("polygon USDC", usdc.balanceOf(address(polygon)));
    }
}
