// SPDX-License-Identifier: MIT
pragma solidity 0.8.14;

import "forge-std/Test.sol";

import {
  ConnextPortalHarness,
  MockDai,
  MockAavePortal
} from "../patch/src/test/25134-h-05-routers-are-not-enforced-to-repay-aave-portal-loan-code.sol";
import {RoutersFacet} from "../src/connext/core/connext/facets/RoutersFacet.sol";
import {TokenRegistry} from "../src/connext/core/connext/helpers/TokenRegistry.sol";
import {CallParams, ExecuteArgs} from "../src/connext/core/connext/libraries/LibConnextStorage.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";

/// @dev Same execute → reconcile → removeRouterLiquidityFor sequence as the original PoC,
///      against the harness compiled with the patched BridgeFacet.
contract Patch_25134 is Test {
  ConnextPortalHarness internal connext;
  TokenRegistry internal registry;
  MockAavePortal internal aave;
  MockDai internal dai;

  uint32 internal constant LOCAL_DOMAIN = 1735353714;
  uint32 internal constant ORIGIN_DOMAIN = 6648936;
  uint256 internal constant AMOUNT = 1_000_000 ether;

  uint256 internal constant ROUTER_PK = uint256(keccak256("router.signing.key"));
  address internal router;
  address internal constant ROUTER_OWNER = address(0xB0B);
  address internal constant USER = address(0xA71CE);
  address internal constant RELAYER = address(0xE0A);
  address internal constant WITHDRAW_TO = address(0xF00D);

  bytes32 internal canonicalId;
  bytes32 internal transferId;

  function setUp() public {
    router = vm.addr(ROUTER_PK);

    connext = new ConnextPortalHarness();
    registry = new TokenRegistry();
    registry.setLocalDomain(LOCAL_DOMAIN);
    aave = new MockAavePortal();
    dai = new MockDai();

    canonicalId = bytes32(uint256(uint160(address(dai))));
    connext.seed(address(registry), address(aave), router, ROUTER_OWNER, address(dai), canonicalId);

    dai.mint(address(aave), AMOUNT);
    dai.mint(address(connext), AMOUNT);
    aave.setRepayEnabled(false);
  }

  function _executeArgs() internal view returns (ExecuteArgs memory args, bytes32 tid) {
    CallParams memory params = CallParams({
      to: USER,
      callData: "",
      originDomain: ORIGIN_DOMAIN,
      destinationDomain: LOCAL_DOMAIN,
      agent: RELAYER,
      recovery: USER,
      callback: address(0),
      callbackFee: 0,
      relayerFee: 0,
      forceSlow: false,
      receiveLocal: false,
      slippageTol: 10000
    });

    tid = keccak256(abi.encode(uint256(0), params, address(0x5EED), canonicalId, LOCAL_DOMAIN, AMOUNT));

    bytes32 routerHash = keccak256(abi.encode(tid, uint256(1)));
    bytes32 digest = ECDSA.toEthSignedMessageHash(routerHash);
    (uint8 v, bytes32 r, bytes32 sSig) = vm.sign(ROUTER_PK, digest);

    address[] memory routers = new address[](1);
    routers[0] = router;
    bytes[] memory sigs = new bytes[](1);
    sigs[0] = abi.encodePacked(r, sSig, v);

    args = ExecuteArgs({
      params: params,
      local: address(dai),
      routers: routers,
      routerSignatures: sigs,
      amount: AMOUNT,
      nonce: 0,
      originSender: address(0x5EED)
    });
  }

  function _drawLoan() internal {
    (ExecuteArgs memory args, bytes32 tid) = _executeArgs();
    transferId = tid;
    vm.prank(RELAYER);
    bytes32 returned = connext.execute(args);
    assertEq(returned, transferId, "transferId mismatch");
    assertEq(dai.balanceOf(USER), AMOUNT, "user did not receive fast-transfer funds");
    assertEq(connext.getAavePortalDebt(transferId), AMOUNT, "portal debt not recorded");
    assertEq(dai.balanceOf(address(aave)), 0, "aave should have lent its reserve");
    assertEq(dai.balanceOf(address(connext)), AMOUNT, "escrow should remain in diamond");
  }

  function _reconcile() internal {
    bytes memory message = connext.buildTransferMessage(
      LOCAL_DOMAIN,
      canonicalId,
      bytes32(uint256(uint160(USER))),
      AMOUNT,
      bytes32(0),
      transferId
    );
    connext.reconcileExposed(ORIGIN_DOMAIN, message);
  }

  function test_patched_exploitBlocked() public {
    _drawLoan();
    _reconcile();

    assertEq(connext.routerBalances(router, address(dai)), 0, "unpaid portal funds were credited");
    assertEq(connext.getAavePortalDebt(transferId), AMOUNT, "portal debt should remain unpaid");
    assertEq(dai.balanceOf(address(connext)), AMOUNT, "diamond should still hold the bridged DAI");

    vm.expectRevert(RoutersFacet.RoutersFacet__removeRouterLiquidity_insufficientFunds.selector);
    vm.prank(ROUTER_OWNER);
    connext.removeRouterLiquidityFor(AMOUNT, address(dai), payable(WITHDRAW_TO), router);

    assertEq(dai.balanceOf(WITHDRAW_TO), 0, "router extracted the loan");
    assertEq(connext.getAavePortalDebt(transferId), AMOUNT, "debt vanished");
    assertEq(aave.unbacked(address(dai)), AMOUNT, "aave unbacked cleared");
    assertEq(dai.balanceOf(address(aave)), 0, "aave reserve changed");
    assertEq(dai.balanceOf(address(connext)), AMOUNT, "diamond escrow moved");
    assertEq(dai.balanceOf(USER), AMOUNT, "user balance changed");

    emit log_named_decimal_uint("Router balance (DAI)       ", connext.routerBalances(router, address(dai)), 18);
    emit log_named_decimal_uint("Diamond escrow (DAI)       ", dai.balanceOf(address(connext)), 18);
    emit log_named_decimal_uint("Connext debt to Aave (DAI) ", connext.getAavePortalDebt(transferId), 18);
  }

  function test_patched_successfulReconcileRepaysAave() public {
    _drawLoan();
    aave.setRepayEnabled(true);
    _reconcile();

    assertEq(connext.getAavePortalDebt(transferId), 0, "portal debt should be cleared");
    assertEq(aave.unbacked(address(dai)), 0, "aave unbacked should be repaid");
    assertEq(dai.balanceOf(address(aave)), AMOUNT, "aave reserve not restored");
    assertEq(dai.balanceOf(address(connext)), 0, "diamond should have spent the escrow on the repayment");
    assertEq(connext.routerBalances(router, address(dai)), 0, "router was credited the principal");
    assertEq(dai.balanceOf(USER), AMOUNT, "user lost the fast transfer");

    vm.expectRevert(RoutersFacet.RoutersFacet__removeRouterLiquidity_insufficientFunds.selector);
    vm.prank(ROUTER_OWNER);
    connext.removeRouterLiquidityFor(AMOUNT, address(dai), payable(WITHDRAW_TO), router);

    emit log_named_decimal_uint("Aave reserve after repay   ", dai.balanceOf(address(aave)), 18);
    emit log_named_decimal_uint("Router balance (DAI)       ", connext.routerBalances(router, address(dai)), 18);
  }

  function test_patched_settleRepaysEscrowedPortalDebt() public {
    _drawLoan();
    _reconcile();
    assertEq(connext.routerBalances(router, address(dai)), 0, "escrow was credited early");

    aave.setRepayEnabled(true);
    connext.settleAavePortal(transferId, address(dai));

    assertEq(connext.getAavePortalDebt(transferId), 0, "settle left portal debt");
    assertEq(aave.unbacked(address(dai)), 0, "settle did not back the loan");
    assertEq(dai.balanceOf(address(aave)), AMOUNT, "aave did not receive the escrow");
    assertEq(dai.balanceOf(address(connext)), 0, "diamond kept the repaid tokens");
    assertEq(connext.routerBalances(router, address(dai)), 0, "router was paid the principal");
    assertEq(dai.balanceOf(WITHDRAW_TO), 0, "router recipient was paid");
    assertEq(dai.balanceOf(USER), AMOUNT, "user balance changed");

    vm.expectRevert(RoutersFacet.RoutersFacet__removeRouterLiquidity_insufficientFunds.selector);
    vm.prank(ROUTER_OWNER);
    connext.removeRouterLiquidityFor(1, address(dai), payable(WITHDRAW_TO), router);

    emit log_named_decimal_uint("Aave reserve after settle  ", dai.balanceOf(address(aave)), 18);
    emit log_named_decimal_uint("Router balance (DAI)       ", connext.routerBalances(router, address(dai)), 18);
  }
}
