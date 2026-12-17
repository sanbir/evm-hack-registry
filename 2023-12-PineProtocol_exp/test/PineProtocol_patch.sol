// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {PineProtocolExploit} from "./2023-12-PineProtocol.sol";

// Patch verification for the Pine Protocol shared-vault flash loan (Dec 2023).
//
// The fix (patch/fix.diff): for token loans, ERC721LendingPool02.flashLoan() no longer
// accepts "balanceOf(_fundSource) is back to where it started" as repayment. It pulls
// _amount + amountFee from the receiver into _fundSource with transferFrom, so WETH that
// the sibling pool's repay() forwards into the same vault during the callback no longer
// pays off the flash loan.
//
// The old pool 0x2405…872f is an EIP-1167 minimal proxy; its logic is the verified
// ERC721LendingPool02 at 0x4cb4…d0ce. patch/runtime/<address>.hex is the patched source
// compiled with that contract's exact compiler settings (bytecode match), built by
// crypto-training's scripts/build-poc-patch.mjs: the same code the EVM Playground runs in
// "Patched" mode. The test etches it over the logic address.
//
// Run offline: _shared/run_poc.sh 2023-12-PineProtocol_exp --match-path test/PineProtocol_patch.sol -vv

interface IWETHLike {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function transfer(address, uint256) external returns (bool);
}

interface IERC721Like {
    function ownerOf(uint256) external view returns (address);
}

interface IPinePool {
    function flashLoan(address payable _receiver, address _reserve, uint256 _amount, bytes memory _params) external;

    function repay(uint256 nftID, uint256 repayAmount, address pineWallet) external returns (bool);

    function _loans(uint256)
        external
        view
        returns (
            uint256 loanStartBlock,
            uint256 loanExpireTimestamp,
            uint32 interestBPS1000000XBlock,
            uint32 maxLTVBPS,
            uint256 borrowedWei,
            uint256 returnedWei,
            uint256 accuredInterestWei,
            uint256 repaidInterestWei,
            address borrower
        );
}

IWETHLike constant WETH = IWETHLike(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2);
IPinePool constant OLD_POOL = IPinePool(0x2405913d54fC46eEAF3Fb092BfB099F46803872f);
IPinePool constant NEW_POOL = IPinePool(0xC3f4659588b13f23E09Ec54783A3c407e39ad589);
address constant OLD_POOL_IMPL = 0x4cB4E3d9e2032e4561aE93Ec4815126371BBD0cE;
IERC721Like constant PPG = IERC721Like(0xBd3531dA5CF5857e7CfAA92426877b022e612cf8);
address constant VAULT = 0xc490E4646A91C3CBaFa8c55540c94Dcd0212037e; // shared _fundSource
address constant PINE_EXPLOITER = 0x05324c970713450bA0Bc12EfD840034FCB0A4BAa; // loan borrower
uint256 constant NFT_ID = 3324;

/// An honest flash-loan user of the patched pool: borrows, does its work, approves the pool
/// to pull the loan back.
contract HonestFlashBorrower {
    function borrow(uint256 amount) external {
        OLD_POOL.flashLoan(payable(address(this)), address(WETH), amount, "");
    }

    function executeOperation(address, uint256 _amount, uint256 _fee, bytes memory) external {
        require(msg.sender == address(OLD_POOL), "not the pool");
        require(WETH.balanceOf(address(this)) >= _amount, "loan not received");
        WETH.approve(msg.sender, _amount + _fee);
    }
}

/// The exploit adapted to the patched pool: it approves the pool to pull the repayment and
/// skips the vault top-up. It can only close the flash loan if it really holds the WETH, i.e.
/// if it pays the new pool's loan out of its own funds.
contract ApprovingRepayer {
    function run() external {
        OLD_POOL.flashLoan(payable(address(this)), address(WETH), WETH.balanceOf(VAULT), "");
    }

    function executeOperation(address, uint256 _amount, uint256 _fee, bytes memory) external {
        WETH.approve(address(NEW_POOL), type(uint256).max);
        NEW_POOL.repay(NFT_ID, _amount, address(0));
        WETH.approve(msg.sender, _amount + _fee);
    }
}

contract PineProtocolPatchTest is Test {
    uint256 constant SEED = 0.3 ether; // the attacker's working capital in the PoC
    string constant PATCHED_RUNTIME = "patch/runtime/0x4cb4e3d9e2032e4561ae93ec4815126371bbd0ce.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 18_835_344);
        vm.label(address(WETH), "WETH");
        vm.label(address(OLD_POOL), "ERC721LendingPool02Old");
        vm.label(OLD_POOL_IMPL, "ERC721LendingPool02 logic");
        vm.label(address(NEW_POOL), "ERC721LendingPool02New");
        vm.label(address(PPG), "PPG");
        vm.label(VAULT, "pineGnosisSafe");
    }

    function _applyPatch() internal {
        vm.etch(OLD_POOL_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _borrowed() internal view returns (uint256 borrowedWei, address borrower) {
        (,,,, borrowedWei,,,, borrower) = NEW_POOL._loans(NFT_ID);
    }

    /// The Playground's exploit contract (test/2023-12-PineProtocol.sol, the same attack as
    /// test/PineProtocol_exp.sol), seeded with the PoC's 0.3 WETH.
    /// The new pool's repay() only accepts a repayment whose tx.origin is the loan's borrower
    /// ("Repay by 3rd party is disabled"), so the calls run with tx.origin = the attacker EOA,
    /// as in the PoC (vm.prank(address(this), pineExploiter)) and the Playground.
    function _deployExploit() internal returns (PineProtocolExploit exploit) {
        exploit = new PineProtocolExploit();
        deal(address(WETH), address(exploit), SEED);
    }

    /// Control: on the original logic the attacker gets NFT 3324 back while the vault's balance
    /// looks untouched.
    function test_vulnerable_nftReclaimedForFree() public {
        uint256 vaultBefore = WETH.balanceOf(VAULT);
        (uint256 borrowedBefore,) = _borrowed();
        assertEq(PPG.ownerOf(NFT_ID), address(NEW_POOL), "NFT is collateral at the start");

        PineProtocolExploit exploit = _deployExploit();
        vm.startPrank(address(this), PINE_EXPLOITER);
        exploit.testExploit();
        vm.stopPrank();

        (uint256 borrowedAfter, address borrowerAfter) = _borrowed();
        emit log_named_decimal_uint("vulnerable: vault WETH before", vaultBefore, 18);
        emit log_named_decimal_uint("vulnerable: vault WETH after", WETH.balanceOf(VAULT), 18);
        emit log_named_decimal_uint("vulnerable: loan principal before", borrowedBefore, 18);
        emit log_named_decimal_uint("vulnerable: exploit WETH left", WETH.balanceOf(address(exploit)), 18);
        emit log_named_address("vulnerable: owner of NFT 3324", PPG.ownerOf(NFT_ID));
        assertEq(PPG.ownerOf(NFT_ID), PINE_EXPLOITER, "collateral released to the attacker");
        assertEq(WETH.balanceOf(VAULT), vaultBefore, "vault balance looks unchanged");
        assertEq(borrowedAfter, 0, "loan cleared");
        assertEq(borrowerAfter, address(0), "loan cleared");
        // The exploit spent only dust of its 0.3 WETH seed to close a 4.2584 WETH loan.
        assertGt(WETH.balanceOf(address(exploit)), 0.29 ether, "attacker paid almost nothing");
    }

    /// The same attack against the patched logic: the old pool pulls the loan back from the
    /// exploit, which cannot pay, so the whole transaction reverts.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 vaultBefore = WETH.balanceOf(VAULT);
        (uint256 borrowedBefore, address borrowerBefore) = _borrowed();

        PineProtocolExploit exploit = _deployExploit();
        vm.startPrank(address(this), PINE_EXPLOITER);
        vm.expectRevert(bytes(""));
        exploit.testExploit();
        vm.stopPrank();

        (uint256 borrowedAfter, address borrowerAfter) = _borrowed();
        emit log_named_decimal_uint("patched: vault WETH before", vaultBefore, 18);
        emit log_named_decimal_uint("patched: vault WETH after", WETH.balanceOf(VAULT), 18);
        emit log_named_decimal_uint("patched: loan principal after", borrowedAfter, 18);
        emit log_named_address("patched: owner of NFT 3324", PPG.ownerOf(NFT_ID));
        assertEq(PPG.ownerOf(NFT_ID), address(NEW_POOL), "collateral stays in the new pool");
        assertEq(borrowedAfter, borrowedBefore, "loan still open");
        assertEq(borrowerAfter, borrowerBefore, "loan still open");
        assertEq(WETH.balanceOf(VAULT), vaultBefore, "vault keeps its WETH");
        assertEq(WETH.balanceOf(address(exploit)), SEED, "exploit keeps only its seed");
    }

    /// Adapting the exploit (approve the pool, skip the top-up) does not help: with the PoC's
    /// 0.3 WETH it still cannot return the 7.3495 WETH it borrowed.
    function test_patched_approvingAttackerStillReverts() public {
        _applyPatch();
        ApprovingRepayer attacker = new ApprovingRepayer();
        deal(address(WETH), address(attacker), SEED);
        vm.startPrank(address(this), PINE_EXPLOITER);
        vm.expectRevert(bytes(""));
        attacker.run();
        vm.stopPrank();
        assertEq(PPG.ownerOf(NFT_ID), address(NEW_POOL), "collateral stays in the new pool");
    }

    /// Functionality: an honest receiver that approves the pool can still flash-borrow the
    /// whole vault, and the vault gets exactly its WETH back.
    function test_patched_flashLoanStillWorks() public {
        _applyPatch();
        uint256 vaultBefore = WETH.balanceOf(VAULT);
        HonestFlashBorrower borrower = new HonestFlashBorrower();
        borrower.borrow(vaultBefore);
        emit log_named_decimal_uint("patched: honest flash loan of", vaultBefore, 18);
        assertEq(WETH.balanceOf(VAULT), vaultBefore, "vault repaid in full");
        assertEq(WETH.balanceOf(address(borrower)), 0, "borrower keeps nothing");
    }

    /// Functionality: a receiver that really funds the new pool's repay() can still use the
    /// flash loan to do it. The repayment then reaches the lenders: the vault ends up with the
    /// loan principal on top of its starting balance.
    function test_patched_selfFundedRepayWorks() public {
        _applyPatch();
        uint256 vaultBefore = WETH.balanceOf(VAULT);
        ApprovingRepayer repayer = new ApprovingRepayer();
        uint256 funds = 5 ether;
        deal(address(WETH), address(repayer), funds);
        vm.prank(address(this), PINE_EXPLOITER);
        repayer.run();
        uint256 paid = funds - WETH.balanceOf(address(repayer));
        emit log_named_decimal_uint("patched: repayer paid of its own WETH", paid, 18);
        emit log_named_decimal_uint("patched: vault WETH gain", WETH.balanceOf(VAULT) - vaultBefore, 18);
        assertEq(PPG.ownerOf(NFT_ID), PINE_EXPLOITER, "NFT returned to the borrower after a real repayment");
        assertGt(paid, 4.258 ether, "the full outstanding loan was paid");
        assertGt(WETH.balanceOf(VAULT), vaultBefore + 4.258 ether, "the principal reached the vault");
    }
}
