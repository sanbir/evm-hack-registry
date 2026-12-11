// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.10;

import "forge-std/Test.sol";

// Patch verification for the 88mph NFT unprotected init() (June 2021).
//
// The fix (patch/fix.diff): init() starts with `require(owner() == address(0), "NFT: initialized")`.
// A fresh EIP-1167 clone has no owner (clones never run the Ownable constructor), so the
// factory's single init call still works; a live clone already has an owner, so a second
// init reverts. The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/contracts/NFT.sol) compiled with the on-chain template's exact compiler
// settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is the same
// code the EVM Playground runs in "Patched" mode. It is etched over the NFT template that
// every clone delegatecalls.
//
// Run: _shared/run_poc.sh 2021-06-88mph_exp --match-path test/88mph_patch.sol -vv

interface INFTPatchTest {
    function init(address newOwner, string calldata tokenName, string calldata tokenSymbol) external;
    function owner() external view returns (address);
    function ownerOf(uint256 tokenId) external view returns (address);
    function balanceOf(address account) external view returns (uint256);
    function mint(address to, uint256 tokenId) external;
    function burn(uint256 tokenId) external;
    function name() external view returns (string memory);
    function symbol() external view returns (string memory);
    function supportsInterface(bytes4 interfaceId) external view returns (bool);
    function transferFrom(address from, address to, uint256 tokenId) external;
}

contract MphNFTPatchTest is Test {
    INFTPatchTest internal constant CLONE = INFTPatchTest(0xF0b7DE03134857391d8D43Ed48e20EDF21461097);
    address internal constant TEMPLATE = 0xDe71B24FE56358cC0ADfd6f2e0f6D8ed9e2CF634;
    address internal constant OWNER_88MPH = 0x904F81EFF3c35877865810CCA9a63f2D9cB7D4DD;
    address internal constant VICTIM = 0xAfD5f60aA8eb4F488eAA0eF98c1C5B0645D9A0A0;
    string constant PATCHED_RUNTIME = "patch/runtime/0xde71b24fe56358cc0adfd6f2e0f6d8ed9e2cf634.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 12_516_705);
        vm.label(address(CLONE), "NFT clone");
        vm.label(TEMPLATE, "NFT template");
        vm.label(OWNER_88MPH, "88mph owner");
        vm.label(VICTIM, "victim");
    }

    function _applyPatch() internal {
        vm.etch(TEMPLATE, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// A new EIP-1167 minimal proxy of the template, as NFTFactory.createClone deploys it.
    function _newClone() internal returns (INFTPatchTest clone) {
        bytes memory code = abi.encodePacked(
            hex"3d602d80600a3d3981f3363d3d373d3d3d363d73", TEMPLATE, hex"5af43d82803e903d91602b57fd5bf3"
        );
        address a;
        assembly {
            a := create(0, add(code, 0x20), mload(code))
        }
        require(a != address(0), "clone deploy failed");
        clone = INFTPatchTest(a);
    }

    /// Control: on the original template anyone re-initializes the live clone, burns the
    /// victim's NFT #1 and forges #1 to itself (the three calls of test/88mph_exp.sol).
    function test_vulnerable_ownershipSeizedAndNftForged() public {
        assertEq(CLONE.owner(), OWNER_88MPH);
        assertEq(CLONE.ownerOf(1), VICTIM);
        uint256 victimBefore = CLONE.balanceOf(VICTIM);

        CLONE.init(address(this), "0", "0");
        CLONE.burn(1);
        CLONE.mint(address(this), 1);

        emit log_named_address("vulnerable: owner after", CLONE.owner());
        emit log_named_address("vulnerable: ownerOf(1) after", CLONE.ownerOf(1));
        emit log_named_uint("vulnerable: victim NFT balance before", victimBefore);
        emit log_named_uint("vulnerable: victim NFT balance after", CLONE.balanceOf(VICTIM));
        emit log_named_uint("vulnerable: attacker NFT balance after", CLONE.balanceOf(address(this)));
        assertEq(CLONE.owner(), address(this), "attacker took ownership");
        assertEq(CLONE.ownerOf(1), address(this), "NFT #1 forged to the attacker");
        assertEq(CLONE.balanceOf(VICTIM), victimBefore - 1, "victim lost NFT #1");
        assertEq(CLONE.balanceOf(address(this)), 1);
    }

    /// Patched: the same three calls. init reverts, and burn/mint fail onlyOwner.
    function test_patched_exploitBlocked() public {
        uint256 victimBefore = CLONE.balanceOf(VICTIM);
        _applyPatch();

        vm.expectRevert(bytes("NFT: initialized"));
        CLONE.init(address(this), "0", "0");
        vm.expectRevert(bytes("Ownable: caller is not the owner"));
        CLONE.burn(1);
        vm.expectRevert(bytes("Ownable: caller is not the owner"));
        CLONE.mint(address(this), 1);

        emit log_named_address("patched: owner after", CLONE.owner());
        emit log_named_address("patched: ownerOf(1) after", CLONE.ownerOf(1));
        emit log_named_uint("patched: victim NFT balance after", CLONE.balanceOf(VICTIM));
        emit log_named_uint("patched: attacker NFT balance after", CLONE.balanceOf(address(this)));
        assertEq(CLONE.owner(), OWNER_88MPH, "88mph is still the owner");
        assertEq(CLONE.ownerOf(1), VICTIM, "victim keeps NFT #1");
        assertEq(CLONE.balanceOf(VICTIM), victimBefore, "victim balance unchanged");
        assertEq(CLONE.balanceOf(address(this)), 0, "attacker forged nothing");
    }

    /// Patched: the legitimate owner keeps its powers on the live clone.
    function test_patched_ownerCanStillMintAndBurn() public {
        _applyPatch();
        address user = makeAddr("user");
        vm.startPrank(OWNER_88MPH);
        CLONE.mint(user, 999_999);
        assertEq(CLONE.ownerOf(999_999), user, "owner mints a deposit NFT");
        CLONE.burn(999_999);
        vm.stopPrank();
        assertEq(CLONE.balanceOf(user), 0, "owner burns it again");
        // The owner itself cannot re-run init either: initialization is one-shot.
        vm.prank(OWNER_88MPH);
        vm.expectRevert(bytes("NFT: initialized"));
        CLONE.init(OWNER_88MPH, "x", "x");
    }

    /// Patched: a new clone (as NFTFactory.createClone deploys it) initializes exactly once
    /// and then works as an ERC721 with the factory's caller as owner.
    function test_patched_freshCloneInitializesOnce() public {
        _applyPatch();
        INFTPatchTest fresh = _newClone();
        address pool = makeAddr("pool");
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        assertEq(fresh.owner(), address(0), "fresh clone has no owner");

        fresh.init(pool, "88mph Deposit", "88MPH-D");
        assertEq(fresh.owner(), pool);
        assertEq(fresh.name(), "88mph Deposit");
        assertEq(fresh.symbol(), "88MPH-D");
        assertTrue(fresh.supportsInterface(0x80ac58cd), "ERC721 registered");

        vm.prank(address(this));
        vm.expectRevert(bytes("NFT: initialized"));
        fresh.init(address(this), "0", "0");
        assertEq(fresh.owner(), pool, "second init rejected");

        vm.prank(pool);
        fresh.mint(alice, 1);
        vm.prank(alice);
        fresh.transferFrom(alice, bob, 1);
        assertEq(fresh.ownerOf(1), bob, "transfers work");
        vm.prank(pool);
        fresh.burn(1);
        assertEq(fresh.balanceOf(bob), 0, "pool burns on withdrawal");
    }

    /// The attack mints with _safeMint to this contract (as the PoC's ContractTest does).
    function onERC721Received(address, address, uint256, bytes memory) public pure returns (bytes4) {
        return this.onERC721Received.selector;
    }
}
