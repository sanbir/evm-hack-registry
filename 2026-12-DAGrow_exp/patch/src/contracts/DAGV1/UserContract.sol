// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/security/ReentrancyGuard.sol";

interface INFTContract {
    function mintTo(address to, uint256 quantity) external returns (uint256);
    function ownerOf(uint256 tokenId) external view returns (address);
    function tokensOfOwner(address owner) external view returns (uint256[] memory);
}

contract UserContract is Ownable, ReentrancyGuard {
    using SafeERC20 for IERC20;

    // -------------------- Data Types --------------------
    struct UserData {
        uint256 userId;
        address userAddress;
        uint256 nftId;
        uint256 fuel;
        string customName;
        uint256 referredBy; // stores referrer's userId (0 if none)
        string referralCode; // unique referral code of this user
    }

    struct ReferrerInfo {
        uint256 userId;
        address userAddress;
    }

    struct ReferrerCode {
        uint256 userId;
        bool active;
    }

    // -------------------- State --------------------
    address public operationalContract;
    IERC20 public fuelToken;
    uint256 public conversionRate; // fuel per 1e18 tokens (handled by proxy but conversion retained)
    uint256 public userCounter;

    // Multi-account support
    mapping(uint256 => UserData) public users; // userId => UserData
    mapping(address => uint256[]) public addressToUserIds; // wallet => list of userIds

    // For O(1) removal of userId from addressToUserIds[addr]
    mapping(uint256 => uint256) public userIdToAddressIndex; // userId => index in addressToUserIds[users[userId].userAddress] (0-based)

    // Names & timestamps
    mapping(string => uint256) private customNameToUserId; // unique custom name => userId
    mapping(uint256 => uint256) public nftMintTime; // userId => mint timestamp

    // Referral codes
    mapping(string => ReferrerCode) public referralCodeToUserId; // referral code => ReferrerCode
    mapping(uint256 => string) public userIdToReferralCode; // userId => referral code

    // Whitelisted caller contracts (e.g., ProxyRegister)
    mapping(address => bool) public whitelistedContracts;

    // -------------------- Events --------------------
    event UserRegistered(
        uint256 indexed userId,
        address indexed userAddress,
        uint256 nftId,
        uint256 indexed referredBy,
        string referralCode,
        string customName,
        uint256 tokenAmount,
        uint256 blockTime
    );

    INFTContract public nftContract;

    event CustomNameSet(uint256 indexed userId, string newName);
    event FuelUpdated(uint256 indexed userId, uint256 newFuel);
    event FuelPurchased(uint256 indexed userId, uint256 tokenAmount, uint256 fuelUnits);
    event FuelConsumed(uint256 indexed userId, uint256 amount, string reason);
    event TokensWithdrawn(uint256 amount, address to);
    event AddressChanged(uint256 indexed userId, address oldAddress, address newAddress);
    event OperationalContractSet(address operational);
    event ContractWhitelisted(address indexed contractAddr, bool status);
    event ConversionRateSet(uint256 newRate);

    // -------------------- Modifiers --------------------
    modifier userExists(uint256 userId) {
        require(users[userId].userAddress != address(0), "User not found");
        _;
    }

    modifier onlyWhitelisted() {
        require(whitelistedContracts[msg.sender], "Caller not whitelisted");
        _;
    }

    modifier ownsUser(uint256 userId, address userAddress) {
        require(users[userId].userAddress == userAddress, "Not owner of userId");
        _;
    }

    modifier nameAvailable(string memory name) {
        // Ensure name is not already used (canonical mapping)
        require(bytes(name).length > 0, "Empty name");
        require(bytes(name).length <= 64, "Name too long");
        require(customNameToUserId[name] == 0, "This name already exists!");
        _;
    }

    // -------------------- Constructor --------------------
    /// @param _tokenAddress fuel token (proxy handles transfers)
    /// @param _conversionRate fuel units per 1e18 token (used for conversion)
    /// @param _nftContract NFT contract address
    /// @param initialOwner owner to transfer ownership to (if zero, deployer stays owner)
    constructor(
        address _tokenAddress,
        uint256 _conversionRate,
        address _nftContract,
        address initialOwner
    )Ownable(initialOwner) {
        require(_tokenAddress != address(0), "Invalid token");
        require(_nftContract != address(0), "Invalid nft contract");

        fuelToken = IERC20(_tokenAddress);
        conversionRate = _conversionRate;
        nftContract = INFTContract(_nftContract);

        // transfer ownership if an explicit initialOwner provided
        if (initialOwner != address(0)) {
            _transferOwnership(initialOwner);
        }
    }

    // -------------------- Admin / Owner --------------------
    function setOperationalContract(address _newContract) external onlyOwner {
        require(_newContract != address(0), "Invalid address");
        operationalContract = _newContract;
        emit OperationalContractSet(_newContract);
    }

    function setWhitelistedContract(address contractAddr, bool status) external onlyOwner {
        require(contractAddr != address(0), "Invalid address");
        whitelistedContracts[contractAddr] = status;
        emit ContractWhitelisted(contractAddr, status);
    }

    function setConversionRate(uint256 newRate) external onlyOwner {
        conversionRate = newRate;
        emit ConversionRateSet(newRate);
    }
    // -------------------- Registration --------------------
    /// @notice Bootstrap function for the very first / special users (no referral required).
    /// Should be called by a whitelisted contract (e.g., ProxyRegister) during initial setup.
    function registerInitialUser(
        uint256 nftId,
        address newUser
    ) external onlyWhitelisted returns (uint256) {
        revert("Registry retired"); // FIX: no new ids, see registerUser()
        require(newUser != address(0), "Invalid newUser");

        // choose initial referral code / name
        string memory defaultName = "dagrow";
        string memory newReferralCode = defaultName;

        // ensure the default code isn't already active (avoid collisions)
        ReferrerCode memory existing = referralCodeToUserId[newReferralCode];
        require(!existing.active, "Default referral code already taken");

        // create user id
        userCounter++;
        uint256 newUserId = userCounter;

        users[newUserId] = UserData({
            userId: newUserId,
            userAddress: newUser,
            nftId: nftId,
            fuel: 100,
            customName: defaultName,
            referredBy: 0, // no referrer
            referralCode: newReferralCode
        });

        // add to address list and store index for O(1) removal later
        addressToUserIds[newUser].push(newUserId);
        userIdToAddressIndex[newUserId] = addressToUserIds[newUser].length - 1;

        nftMintTime[newUserId] = block.timestamp;

        // mark referral code active and point to this user
        referralCodeToUserId[newReferralCode] = ReferrerCode({
            userId: newUserId,
            active: true
        });

        userIdToReferralCode[newUserId] = newReferralCode;

        // maintain customName uniqueness mapping
        customNameToUserId[defaultName] = newUserId;

        emit UserRegistered(
            newUserId,
            newUser,
            nftId,
            0,
            newReferralCode,
            defaultName,
            100000000000000000000,
            block.timestamp
        );
        emit CustomNameSet(newUserId, defaultName);
        emit FuelUpdated(newUserId, 100);

        return newUserId;
    }

    function registerUser(
        uint256 nftId,
        string calldata referralCode, // REQUIRED; must exist and be active
        address newUser,
        string memory name,
        uint256 tokenAmount
    ) external onlyWhitelisted returns (uint256) {
        // FIX: this registry is retired. Its users were copied to the live registry, which
        // allocates every new id. An id minted here repeats a number the live registry has
        // already given to another user, and contracts that still resolve callers through
        // this registry would treat the newcomer as that user.
        revert("Registry retired");
        require(newUser != address(0), "Invalid newUser");
        require(bytes(referralCode).length > 0, "Referral code required");
        require(bytes(name).length > 0, "Name required");
        require(bytes(name).length <= 64, "Name too long");

        // Look up the referrer struct and ensure it's active
        ReferrerCode memory refInfo = referralCodeToUserId[referralCode];
        require(refInfo.userId != 0 && refInfo.active, "Invalid referral code");

        uint256 refUserId = refInfo.userId;

        // Ensure new referral code (derived from name) is not already in use (active)
        string memory newReferralCode = name;
        ReferrerCode memory existing = referralCodeToUserId[newReferralCode];
        require(!existing.active, "Referral code already taken");

        // Ensure name uniqueness (canonical)
        require(customNameToUserId[name] == 0, "Name already taken");

        // Create user
        userCounter++;
        uint256 newUserId = userCounter;

        users[newUserId] = UserData({
            userId: newUserId,
            userAddress: newUser,
            nftId: nftId,
            fuel: 100,
            customName: name,
            referredBy: refUserId,
            referralCode: newReferralCode
        });

        // add to address list and store index for O(1) removal later
        addressToUserIds[newUser].push(newUserId);
        userIdToAddressIndex[newUserId] = addressToUserIds[newUser].length - 1;

        nftMintTime[newUserId] = block.timestamp;

        // Mark new referral code as active and point to this user
        referralCodeToUserId[newReferralCode] = ReferrerCode({
            userId: newUserId,
            active: true
        });

        // keep reverse mapping if you need it
        userIdToReferralCode[newUserId] = newReferralCode;

        // maintain customName uniqueness mapping
        customNameToUserId[name] = newUserId;

        emit UserRegistered(
            newUserId,
            newUser,
            nftId,
            refUserId,
            newReferralCode,
            name,
            tokenAmount,
            block.timestamp
        );
        emit CustomNameSet(newUserId, name);
        emit FuelUpdated(newUserId, 100);

        return newUserId;
    }

    // -------------------- Lookup --------------------
    function getUserByAddressAndNft(address wallet, uint256 tokenId) external view returns (UserData memory) {
        // 1) Source of truth for current owner
        require(nftContract.ownerOf(tokenId) == wallet, "Address is not current owner");

        // 2) Search this wallet's userIds for the one tied to tokenId
        uint256[] storage ids = addressToUserIds[wallet];
        uint256 len = ids.length;

        for (uint256 i; i < len; ) {
            uint256 uid = ids[i];
            if (users[uid].nftId == tokenId) {
                return users[uid];
            }
            unchecked {
                ++i;
            }
        }

        revert("User not found for wallet+token");
    }

    // -------------------- Profile & Fuel --------------------
    /// @notice Set a unique custom name for a specific userId you own.
    function setCustomName(
        uint256 userId,
        string memory newName,
        address userAddress
    )
        external onlyWhitelisted 
        userExists(userId)
        ownsUser(userId, userAddress)
        nameAvailable(newName)
        nonReentrant 
        returns (bool)
    {
        UserData storage u = users[userId];

        // old referral code (may be empty)
        string memory oldName = u.customName;

        // verify sufficient fuel (explicit check)
        require(u.fuel >= 10, "Insufficient fuel to set name");
      

        // If there's a previous custom name, remove mapping so it can't be reused
        if (bytes(oldName).length > 0) {
            // mark old referral code inactive (if used as referral)
            if (referralCodeToUserId[oldName].userId == userId) {
                referralCodeToUserId[oldName].active = false;
            }
            // remove from canonical name mapping permanently (name cannot be reused)
            delete customNameToUserId[oldName];
        }

        // Update user's name and referral code
        u.customName = newName;
        u.referralCode = newName;

        // Mark the new referral code as active and point it to this user
        referralCodeToUserId[newName] = ReferrerCode({
            userId: userId,
            active: true
        });

        // Keep canonical mapping for name uniqueness (persist - cannot be reused)
        customNameToUserId[newName] = userId;

        // Keep reverse mapping in sync
        userIdToReferralCode[userId] = newName;

        emit CustomNameSet(userId, newName);
        emit FuelConsumed(userId, 10, "Name Updated");
        emit FuelUpdated(userId, u.fuel);
        return true;
    }

    function getUserByReferralCode(string calldata code) external view returns (bool) {
        ReferrerCode memory info = referralCodeToUserId[code];
        return info.userId != 0 && info.active;
    }
   
    /// @notice Buy fuel for a specific userId you own. Proxy handles token transfers.
    /// @param tokenAmount amount of ERC20 tokens (18 decimals) to spend (proxy already charged)
    function buyFuel(
        uint256 userId,
        uint256 tokenAmount,
        address userAddress,
        uint256 tokenPrice
    ) external onlyWhitelisted userExists(userId) ownsUser(userId, userAddress) nonReentrant returns (bool) {
        require(tokenAmount > 0, "tokenAmount zero");

        // Proxy is expected to move tokens; this function simply credits fuel based on tokenAmount.
        uint256 fuelUnits =( (tokenAmount * tokenPrice) / 1e18)/1e18;
        users[userId].fuel += fuelUnits;

        emit FuelPurchased(userId, tokenAmount, fuelUnits);
        emit FuelUpdated(userId, users[userId].fuel);
        return true;
    }

    /// @notice Deduct fuel (caller must own userId)
    function deductFuel(
        uint256 userId,
        uint256 fuelUnits,
        address userAddress,
        string memory reason
    ) external onlyWhitelisted userExists(userId) ownsUser(userId, userAddress) nonReentrant returns (bool) {
        require(fuelUnits > 0, "fuelUnits zero");
        UserData storage u = users[userId];
        require(u.fuel >= fuelUnits, "Insufficient fuel");
        u.fuel -= fuelUnits;

        emit FuelConsumed(userId, fuelUnits, reason);
        emit FuelUpdated(userId, u.fuel);
        return true;
    }

    /// @notice Get current fuel on chain.
    function getCurrentFuel(uint256 userId) external view userExists(userId) returns (uint256) {
        uint256 lastMint = nftMintTime[userId];
        require(lastMint > 0, "No mint timestamp");

        uint256 weeksElapsed = (block.timestamp - lastMint) / 1 weeks;
        uint256 decay = weeksElapsed * 5;

        uint256 storedFuel = users[userId].fuel;

        if (storedFuel <= decay) {
            return 0; // all fuel decayed
        } else {
            return storedFuel - decay;
        }
    }

    // -------------------- Views --------------------
    function isNameTaken(string calldata name) external view returns (bool) {
        return customNameToUserId[name] != 0;
    }

    function getUserIdsByAddress(address user) external view returns (uint256[] memory) {
        return addressToUserIds[user];
    }

    function getUserById(uint256 userId) external view returns (UserData memory) {
        return users[userId];
    }

    function getReferrerDetails(uint256 userId) external view returns (uint256, address) {
        uint256 referrerId = users[userId].referredBy;

        // If no referrer, return (0, address(0))
        if (referrerId == 0) {
            return (0, address(0));
        }

        return (referrerId, users[referrerId].userAddress);
    }

    /// @notice Return referrer chain as userIds and address up to 15 levels
    function getReferralChain(uint256 userId) external view returns (ReferrerInfo[] memory) {
        uint256 maxLevels = 15;
        ReferrerInfo[] memory referrers = new ReferrerInfo[](maxLevels);
        uint256 currentLevel = 0;
        uint256 currentRefUserId = users[userId].referredBy;

        while (currentRefUserId != 0 && currentLevel < maxLevels) {
            UserData storage refUser = users[currentRefUserId];
            referrers[currentLevel] = ReferrerInfo({
                userId: currentRefUserId,
                userAddress: refUser.userAddress
            });

            currentRefUserId = refUser.referredBy;
            currentLevel++;
        }

        // shrink array to actual length
        assembly {
            mstore(referrers, currentLevel)
        }
        return referrers;
    }

    // -------------------- Address Management --------------------
    /// @notice Change the owner address of a given userId you currently own.
    function changeUserAddress(
        uint256 userId,
        address newAddress,
        address userAddress
    ) external onlyWhitelisted userExists(userId) ownsUser(userId, userAddress) nonReentrant returns (bool) {
        require(newAddress != address(0), "Invalid new address");
        require(newAddress != users[userId].userAddress, "Same address");

        address oldAddress = users[userId].userAddress;

        // ensure enough fuel
        UserData storage u = users[userId];
        require(u.fuel >= 50, "Insufficient fuel for transfer");
        u.fuel = u.fuel - 50;

        // Remove userId from oldAddress list in O(1) using index mapping
        uint256 idx = userIdToAddressIndex[userId];
        uint256[] storage oldList = addressToUserIds[oldAddress];
        uint256 lastIndex = oldList.length - 1;

        if (oldList.length > 0) {
            // swap-and-pop only if this userId exists in mapping (index must be valid)
            require(oldList[idx] == userId, "Index mismatch");
            if (idx != lastIndex) {
                uint256 movedUserId = oldList[lastIndex];
                oldList[idx] = movedUserId;
                // update moved user's index
                userIdToAddressIndex[movedUserId] = idx;
            }
            oldList.pop();
        }

        // add userId to newAddress list and store index
        addressToUserIds[newAddress].push(userId);
        userIdToAddressIndex[userId] = addressToUserIds[newAddress].length - 1;

        // update stored user address
        users[userId].userAddress = newAddress;

        emit AddressChanged(userId, oldAddress, newAddress);
        emit FuelConsumed(userId, 50, "NFT Transfer");
        emit FuelUpdated(userId, u.fuel);
        return true;
    }
}
