// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";

// Patch verification for the OlympusDAO / Bond Protocol BondFixedExpiryTeller exploit (Oct 2022).
//
// The fix (patch/fix.diff): redeem() reads underlying() and expiry() from the supplied token once
// and requires token_ == bondTokens[underlying][expiry] (the teller's registry of the bond-token
// clones it deployed) before burning or paying out, the check Bond Protocol shipped in
// bond-contracts commit cc252d6. The patched runtime in patch/runtime/<address>.hex is the patched
// source (patch/src/...) compiled with the on-chain contract's exact compiler settings,
// immutables carried over; it is built by crypto-training's scripts/build-poc-patch.mjs and is
// the same code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2022-10-OlympusDao_exp --match-path test/OlympusDao_patch.sol -vv

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

interface ITeller {
    function redeem(address token_, uint256 amount_) external;
    function deploy(address underlying_, uint48 expiry_) external returns (address);
    function create(address underlying_, uint48 expiry_, uint256 amount_) external returns (address, uint256);
    function bondTokens(address underlying_, uint48 expiry_) external view returns (address);
}

address constant OHM_ADDR = 0x64aa3364F17a4D01c6f1751Fd97C2BD3D7e7f1D5;
ITeller constant TELLER = ITeller(0x007FE7c498A2Cf30971ad8f2cbC36bd14Ac51156);

/// The fake bond token from test/OlympusDao_exp.sol.
contract FakeBondToken {
    function underlying() external pure returns (address) {
        return OHM_ADDR;
    }

    function expiry() external pure returns (uint48 _expiry) {
        return 1;
    }

    function burn(address, uint256) external pure {
        // do nothing
    }
}

// The teller's ERC20BondToken implementation (immutable bondTokenImplementation); every bond
// token the teller deploys is a ClonesWithImmutableArgs clone that delegates to it. The PoC's
// trimmed fork state (anvil_state.json) has no code there, so the functionality test installs the
// implementation's verified on-chain runtime (ERC20BondToken, v0.8.15, read with eth_getCode).
address constant BOND_TOKEN_IMPL = 0x545642A65783B445D0F97A8cA01130bA8Bfc3F45;
bytes constant BOND_TOKEN_IMPL_RUNTIME =
    hex"608060405234801561001057600080fd5b50600436106100df5760003560e01c80636f307dc31161008c5780639dc29fac116100665780639dc29fac146101d3578063a9059cbb146101e6578063dd62ed3e146101f9578063e184c9be1461022457600080fd5b80636f307dc31461017e57806370a08231146101ab57806395d89b41146101cb57600080fd5b806323b872dd116100bd57806323b872dd1461013c578063313ce5671461014f57806340c10f191461016957600080fd5b806306fdde03146100e4578063095ea7b31461010257806318160ddd14610125575b600080fd5b6100ec610243565b6040516100f991906107ad565b60405180910390f35b610115610110366004610849565b610275565b60405190151581526020016100f9565b61012e60005481565b6040519081526020016100f9565b61011561014a366004610873565b6102ee565b610157610432565b60405160ff90911681526020016100f9565b61017c610177366004610849565b610443565b005b6101866104bd565b60405173ffffffffffffffffffffffffffffffffffffffff90911681526020016100f9565b61012e6101b93660046108af565b60016020526000908152604090205481565b6100ec6104c9565b61017c6101e1366004610849565b6104d5565b6101156101f4366004610849565b61054b565b61012e6102073660046108d1565b600260209081526000928352604080842090915290825290205481565b61022c6105d0565b60405165ffffffffffff90911681526020016100f9565b606061024f60006105d8565b60405160200161026191815260200190565b604051602081830303815290604052905090565b33600081815260026020908152604080832073ffffffffffffffffffffffffffffffffffffffff8716808552925280832085905551919290917f8c5be1e5ebec7d5bd14f71427d1e84f3dd0314c0f7b2291e5b200ac8c7c3b925906102dd9086815260200190565b60405180910390a350600192915050565b73ffffffffffffffffffffffffffffffffffffffff831660009081526002602090815260408083203384529091528120547fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff8114610382576103508382610933565b73ffffffffffffffffffffffffffffffffffffffff861660009081526002602090815260408083203384529091529020555b73ffffffffffffffffffffffffffffffffffffffff8516600090815260016020526040812080548592906103b7908490610933565b909155505073ffffffffffffffffffffffffffffffffffffffff808516600081815260016020526040908190208054870190555190918716907fddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef9061041f9087815260200190565b60405180910390a3506001949350505050565b600061043e6040610618565b905090565b61044b61065b565b73ffffffffffffffffffffffffffffffffffffffff163373ffffffffffffffffffffffffffffffffffffffff16146104af576040517f5451629900000000000000000000000000000000000000000000000000000000815260040160405180910390fd5b6104b98282610667565b5050565b600061043e60416106df565b606061024f60206105d8565b6104dd61065b565b73ffffffffffffffffffffffffffffffffffffffff163373ffffffffffffffffffffffffffffffffffffffff1614610541576040517f5451629900000000000000000000000000000000000000000000000000000000815260040160405180910390fd5b6104b98282610722565b3360009081526001602052604081208054839190839061056c908490610933565b909155505073ffffffffffffffffffffffffffffffffffffffff8316600081815260016020526040908190208054850190555133907fddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef906102dd9086815260200190565b600061043e60555b60008061060d7ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffe368181013560f01c90030190565b929092013592915050565b60008061064d7ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffe368181013560f01c90030190565b929092013560f81c92915050565b600061043e60756106df565b80600080828254610678919061094a565b909155505073ffffffffffffffffffffffffffffffffffffffff82166000818152600160209081526040808320805486019055518481527fddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef91015b60405180910390a35050565b6000806107147ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffe368181013560f01c90030190565b929092013560601c92915050565b73ffffffffffffffffffffffffffffffffffffffff821660009081526001602052604081208054839290610757908490610933565b909155505060008054829003815560405182815273ffffffffffffffffffffffffffffffffffffffff8416907fddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef906020016106d3565b600060208083528351808285015260005b818110156107da578581018301518582016040015282016107be565b818111156107ec576000604083870101525b50601f017fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffe016929092016040019392505050565b803573ffffffffffffffffffffffffffffffffffffffff8116811461084457600080fd5b919050565b6000806040838503121561085c57600080fd5b61086583610820565b946020939093013593505050565b60008060006060848603121561088857600080fd5b61089184610820565b925061089f60208501610820565b9150604084013590509250925092565b6000602082840312156108c157600080fd5b6108ca82610820565b9392505050565b600080604083850312156108e457600080fd5b6108ed83610820565b91506108fb60208401610820565b90509250929050565b7f4e487b7100000000000000000000000000000000000000000000000000000000600052601160045260246000fd5b60008282101561094557610945610904565b500390565b6000821982111561095d5761095d610904565b50019056fea2646970667358221220c8da044c7c272f0a798d9c776f7d9e2ad18d0343c644e66bfcf0410b65200d0b64736f6c634300080f0033";

contract OlympusDaoPatchTest is Test {
    error Teller_UnsupportedToken();
    error Teller_TokenNotMatured(uint48 maturesOn);

    IERC20Min constant OHM = IERC20Min(OHM_ADDR);
    // The fork state already has code at this test contract's first CREATE address (the
    // original test hits CreateCollision there), so the fake token is deployed with CREATE2.
    bytes32 constant FAKE_SALT = bytes32("olympus-patch");
    string constant PATCHED_RUNTIME = "patch/runtime/0x007fe7c498a2cf30971ad8f2cbc36bd14ac51156.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 15_794_363);
        vm.label(OHM_ADDR, "OHM");
        vm.label(address(TELLER), "BondFixedExpiryTeller");
    }

    function _applyPatch() internal {
        vm.etch(address(TELLER), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: the unpatched teller pays its whole OHM balance out for a fake token.
    function test_vulnerable_fakeTokenDrainsTeller() public {
        uint256 tellerBefore = OHM.balanceOf(address(TELLER));
        address fakeToken = address(new FakeBondToken{salt: FAKE_SALT}());
        TELLER.redeem(fakeToken, tellerBefore);
        emit log_named_decimal_uint("vulnerable: attacker OHM", OHM.balanceOf(address(this)), 9);
        emit log_named_decimal_uint("vulnerable: teller OHM after", OHM.balanceOf(address(TELLER)), 9);
        assertEq(tellerBefore, 30_437_077_948_152, "teller collateral at the fork block");
        assertEq(OHM.balanceOf(address(this)), tellerBefore, "attacker receives the teller's whole balance");
        assertEq(OHM.balanceOf(address(TELLER)), 0, "teller drained");
    }

    /// The same attack against the patched teller reverts; the collateral stays.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 tellerBefore = OHM.balanceOf(address(TELLER));
        address fakeToken = address(new FakeBondToken{salt: FAKE_SALT}());

        vm.expectRevert(Teller_UnsupportedToken.selector);
        TELLER.redeem(fakeToken, tellerBefore);

        emit log_named_decimal_uint("patched: teller OHM after", OHM.balanceOf(address(TELLER)), 9);
        assertEq(OHM.balanceOf(address(TELLER)), tellerBefore, "teller keeps its collateral");
        assertEq(OHM.balanceOf(address(this)), 0, "attacker gets nothing");
    }

    /// A genuine bond token still works: deploy + create mints it, redeem before expiry is
    /// refused, and after expiry it redeems 1:1 for the underlying.
    function test_patched_genuineBondTokenRedeems() public {
        _applyPatch();
        assertEq(BOND_TOKEN_IMPL.code.length, 0, "fork state lacks the bond-token implementation");
        vm.etch(BOND_TOKEN_IMPL, BOND_TOKEN_IMPL_RUNTIME);
        address alice = makeAddr("alice");
        uint256 deposit = 100e9; // 100 OHM
        deal(OHM_ADDR, alice, deposit);
        uint48 expiry = uint48(block.timestamp + 1 days);

        vm.startPrank(alice);
        address bondToken = TELLER.deploy(OHM_ADDR, expiry);
        assertEq(TELLER.bondTokens(OHM_ADDR, expiry), bondToken, "registered by the teller");
        OHM.approve(address(TELLER), deposit);
        (, uint256 minted) = TELLER.create(OHM_ADDR, expiry, deposit);
        assertGt(minted, 0, "bond tokens minted");
        assertEq(IERC20Min(bondToken).balanceOf(alice), minted);

        vm.expectRevert(abi.encodeWithSelector(Teller_TokenNotMatured.selector, expiry));
        TELLER.redeem(bondToken, minted);

        vm.warp(expiry);
        uint256 tellerBefore = OHM.balanceOf(address(TELLER));
        TELLER.redeem(bondToken, minted);
        vm.stopPrank();

        emit log_named_decimal_uint("patched: alice redeemed OHM", OHM.balanceOf(alice), 9);
        assertEq(IERC20Min(bondToken).balanceOf(alice), 0, "bond tokens burned");
        assertEq(OHM.balanceOf(alice), minted, "alice gets the underlying back 1:1");
        assertEq(OHM.balanceOf(address(TELLER)), tellerBefore - minted, "teller pays exactly the redeemed amount");
    }
}
