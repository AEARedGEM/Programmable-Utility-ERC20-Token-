// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import "@openzeppelin/contracts/token/ERC20/extensions/ERC20Burnable.sol";
import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/security/ReentrancyGuard.sol";
import "@openzeppelin/contracts/security/Pausable.sol";
import "@openzeppelin/contracts/proxy/utils/Initializable.sol";

/**
 * @title LuxuryX ERC20 Programmable Token
 * @dev Hybrid production version combining best features
 * Fixed: Removed ERC20Capped inheritance - max supply handled in mint() function
 */
contract LuxuryXERC20Programmable is 
    ERC20, 
    ERC20Burnable,
    Ownable, 
    ReentrancyGuard, 
    Pausable, 
    Initializable 
{
    // ============ Structs ============
    
    struct TaxConfig {
        uint16 buyTaxBps;      // Basis points (1% = 100 bps)
        uint16 sellTaxBps;     // Basis points
        uint16 maxTaxBps;      // Maximum allowed (e.g., 2000 = 20%)
        address taxCollector;  // Where taxes go
    }
    
    struct LimitsConfig {
        uint256 maxWalletAmount;     // Max tokens per wallet
        uint256 maxTransactionAmount; // Max per transaction
        uint256 minTransferDelay;     // Seconds between transfers
    }
    
    // New struct to group initialization parameters
    struct InitParams {
        address initialOwner;
        string name;
        string symbol;
        uint256 initialSupply;
        uint8 decimals;
        uint256 maxSupply;      // Used for minting limit
        TaxConfig tax;
        LimitsConfig limits;
    }
    
    // ============ State Variables ============
    
    uint8 private _customDecimals;
    bool public mintingFinished;
    uint256 public maxSupply;    // Track max supply separately
    
    // Security Features
    mapping(address => bool) private _blacklisted;
    mapping(address => bool) private _excludedFromFees;
    mapping(address => uint256) private _lastTransferTime;
    
    // Tax Configuration
    TaxConfig public taxConfig;
    
    // Limits Configuration
    LimitsConfig public limitsConfig;
    mapping(address => bool) public excludedFromLimits;
    
    // Storage for name/symbol
    string private _storedName;
    string private _storedSymbol;
    
    // ============ Events ============
    
    event Initialized(
        address indexed owner,
        string name,
        string symbol,
        uint256 initialSupply,
        uint8 decimals,
        uint256 maxSupply
    );
    
    event BlacklistUpdated(address indexed account, bool isBlacklisted);
    event BlackFundsDestroyed(address indexed account, uint256 amount);
    event TaxUpdated(uint16 buyTaxBps, uint16 sellTaxBps);
    event TaxCollectorUpdated(address indexed newCollector);
    event LimitsUpdated(uint256 maxWallet, uint256 maxTx, uint256 minDelay);
    event ExcludedFromFees(address indexed account, bool excluded);
    event ExcludedFromLimits(address indexed account, bool excluded);
    event MintingFinished();
    event Mint(address indexed to, uint256 amount);
    event Airdrop(address[] recipients, uint256[] amounts);
    event FundsRecovered(address indexed token, address indexed to, uint256 amount);
    
    // ============ Constructor ============
    
    /**
     * @dev Constructor - required to pass arguments to base contracts
     * Fixed: Removed ERC20Capped from inheritance
     */
    constructor() 
        ERC20("", "") 
        Ownable(msg.sender)
    {
        _disableInitializers();
    }
    
    // ============ Initializer ============
    
    /**
     * @dev Initialize token using struct to avoid stack too deep
     */
    function initialize(InitParams calldata params) external initializer {
        // Validation
        require(params.initialOwner != address(0), "Invalid owner");
        require(bytes(params.name).length > 0, "Name required");
        require(bytes(params.symbol).length > 0, "Symbol required");
        require(params.initialSupply > 0, "Initial supply > 0");
        require(params.decimals <= 18, "Decimals <= 18");
        require(params.maxSupply >= params.initialSupply, "Max supply >= initial");
        require(params.tax.maxTaxBps <= 5000, "Max tax <= 50%");
        require(params.tax.buyTaxBps <= params.tax.maxTaxBps, "Buy tax <= max");
        require(params.tax.sellTaxBps <= params.tax.maxTaxBps, "Sell tax <= max");
        require(params.tax.taxCollector != address(0), "Valid tax collector");
        
        // Store name and symbol
        _storedName = params.name;
        _storedSymbol = params.symbol;
        
        // Set decimals
        _customDecimals = params.decimals;
        
        // Set max supply
        maxSupply = params.maxSupply;
        
        // Set tax config
        taxConfig = params.tax;
        
        // Set limits
        limitsConfig = params.limits;
        
        // Mint initial supply
        if (params.initialSupply > 0) {
            _mint(params.initialOwner, params.initialSupply);
        }
        
        // Transfer ownership
        _transferOwnership(params.initialOwner);
        
        // Exclude owner and this contract from fees/limits
        _excludedFromFees[params.initialOwner] = true;
        _excludedFromFees[address(this)] = true;
        _excludedFromFees[params.tax.taxCollector] = true;
        
        excludedFromLimits[params.initialOwner] = true;
        excludedFromLimits[address(this)] = true;
        excludedFromLimits[params.tax.taxCollector] = true;
        
        emit Initialized(
            params.initialOwner,
            params.name,
            params.symbol,
            params.initialSupply,
            params.decimals,
            params.maxSupply
        );
    }
    
    // ============ Override Functions ============
    
    function name() public view override returns (string memory) {
        return bytes(_storedName).length > 0 ? _storedName : super.name();
    }
    
    function symbol() public view override returns (string memory) {
        return bytes(_storedSymbol).length > 0 ? _storedSymbol : super.symbol();
    }
    
    function decimals() public view override returns (uint8) {
        return _customDecimals > 0 ? _customDecimals : super.decimals();
    }
    
    /**
     * @dev Override _update - removed ERC20Capped from override list
     */
    function _update(address from, address to, uint256 value) 
        internal 
        override(ERC20) 
        whenNotPaused
    {
        super._update(from, to, value);
    }
    
    // ============ Modifiers ============
    
    modifier notBlacklisted(address account) {
        require(!_blacklisted[account], "Account blacklisted");
        _;
    }
    
    modifier mintingNotFinished() {
        require(!mintingFinished, "Minting finished");
        _;
    }
    
    // ============ Core Transfer Logic ============
    
    /**
     * @dev Transfer with compliance checks
     */
    function transfer(address to, uint256 amount) 
        public 
        virtual 
        override 
        notBlacklisted(msg.sender)
        notBlacklisted(to)
        returns (bool) 
    {
        _validateTransfer(msg.sender, to, amount);
        uint256 amountAfterTax = _applyTax(msg.sender, to, amount);
        bool success = super.transfer(to, amountAfterTax);
        _recordTransferTime(msg.sender, to);
        return success;
    }
    
    /**
     * @dev TransferFrom with compliance checks
     */
    function transferFrom(address from, address to, uint256 amount) 
        public 
        virtual 
        override 
        notBlacklisted(from)
        notBlacklisted(to)
        returns (bool) 
    {
        _validateTransfer(from, to, amount);
        uint256 amountAfterTax = _applyTax(from, to, amount);
        bool success = super.transferFrom(from, to, amountAfterTax);
        _recordTransferTime(from, to);
        return success;
    }
    
    /**
     * @dev Validate transfer against all limits
     */
    function _validateTransfer(address from, address to, uint256 amount) internal view {
        require(amount > 0, "Amount > 0");
        require(from != address(0), "Transfer from zero");
        require(to != address(0), "Transfer to zero");
        
        // Check transaction limit
        if (limitsConfig.maxTransactionAmount > 0 && !excludedFromLimits[from]) {
            require(amount <= limitsConfig.maxTransactionAmount, "Exceeds max tx");
        }
        
        // Check wallet limit
        if (limitsConfig.maxWalletAmount > 0 && 
            !excludedFromLimits[to] && 
            to != address(0) && 
            to != address(this)) {
            require(balanceOf(to) + amount <= limitsConfig.maxWalletAmount, "Exceeds wallet limit");
        }
        
        // Check transfer delay (anti-bot)
        if (limitsConfig.minTransferDelay > 0 && 
            !excludedFromLimits[from] && 
            !excludedFromLimits[to]) {
            uint256 lastTransfer = _lastTransferTime[from];
            if (lastTransfer > 0) {
                require(
                    block.timestamp >= lastTransfer + limitsConfig.minTransferDelay,
                    "Transfer too frequent"
                );
            }
        }
    }
    
    /**
     * @dev Apply buy/sell tax
     */
    function _applyTax(address from, address to, uint256 amount) internal returns (uint256) {
        // No tax if excluded
        if (_excludedFromFees[from] || _excludedFromFees[to]) {
            return amount;
        }
        
        uint256 taxAmount = 0;
        
        // Check if buy (from owner/taxCollector to user)
        if (from == owner() || from == taxConfig.taxCollector) {
            taxAmount = (amount * taxConfig.buyTaxBps) / 10000;
        }
        // Check if sell (from user to owner/taxCollector)
        else if (to == owner() || to == taxConfig.taxCollector) {
            taxAmount = (amount * taxConfig.sellTaxBps) / 10000;
        }
        
        if (taxAmount > 0) {
            // Transfer tax to collector using internal transfer
            super._update(from, taxConfig.taxCollector, taxAmount);
            emit Transfer(from, taxConfig.taxCollector, taxAmount);
            return amount - taxAmount;
        }
        
        return amount;
    }
    
    /**
     * @dev Record transfer time for anti-bot
     */
    function _recordTransferTime(address from, address to) internal {
        if (limitsConfig.minTransferDelay > 0) {
            _lastTransferTime[from] = block.timestamp;
            _lastTransferTime[to] = block.timestamp;
        }
    }
    
    // ============ Minting Functions ============
    
    /**
     * @dev Mint new tokens (only owner)
     * Fixed: Now uses maxSupply state variable instead of cap()
     */
    function mint(address to, uint256 amount) 
        public 
        onlyOwner 
        nonReentrant 
        mintingNotFinished 
    {
        require(to != address(0), "Invalid recipient");
        require(amount > 0, "Amount > 0");
        require(totalSupply() + amount <= maxSupply, "Exceeds max supply");
        
        _mint(to, amount);
        emit Mint(to, amount);
    }
    
    /**
     * @dev Finish minting permanently
     */
    function finishMinting() external onlyOwner {
        mintingFinished = true;
        emit MintingFinished();
    }
    
    // ============ Airdrop Function ============
    
    /**
     * @dev Distribute tokens to multiple recipients
     */
    function airdrop(address[] calldata recipients, uint256[] calldata amounts) 
        external 
        onlyOwner 
        nonReentrant 
    {
        require(recipients.length == amounts.length, "Length mismatch");
        require(recipients.length > 0, "Empty arrays");
        require(recipients.length <= 500, "Too many recipients");
        
        uint256 totalAmount = 0;
        for (uint256 i = 0; i < recipients.length; i++) {
            require(recipients[i] != address(0), "Zero address");
            require(amounts[i] > 0, "Zero amount");
            require(!_blacklisted[recipients[i]], "Blacklisted");
            totalAmount += amounts[i];
        }
        
        require(balanceOf(owner()) >= totalAmount, "Insufficient balance");
        
        for (uint256 i = 0; i < recipients.length; i++) {
            _transfer(owner(), recipients[i], amounts[i]);
        }
        
        emit Airdrop(recipients, amounts);
    }
    
    // ============ Blacklist Management ============
    
    function addToBlacklist(address account) external onlyOwner {
        require(account != address(0), "Zero address");
        require(account != owner(), "Cannot blacklist owner");
        require(!_blacklisted[account], "Already blacklisted");
        
        _blacklisted[account] = true;
        emit BlacklistUpdated(account, true);
    }
    
    function removeFromBlacklist(address account) external onlyOwner {
        require(_blacklisted[account], "Not blacklisted");
        
        _blacklisted[account] = false;
        emit BlacklistUpdated(account, false);
    }
    
    function isBlacklisted(address account) external view returns (bool) {
        return _blacklisted[account];
    }
    
    /**
     * @dev Destroy funds of blacklisted account
     */
    function destroyBlacklistedFunds(address account) external onlyOwner nonReentrant {
        require(_blacklisted[account], "Not blacklisted");
        
        uint256 balance = balanceOf(account);
        require(balance > 0, "No balance");
        
        _burn(account, balance);
        emit BlackFundsDestroyed(account, balance);
    }
    
    // ============ Tax Management ============
    
    function updateTax(uint16 buyTaxBps, uint16 sellTaxBps) external onlyOwner {
        require(buyTaxBps <= taxConfig.maxTaxBps, "Buy tax > max");
        require(sellTaxBps <= taxConfig.maxTaxBps, "Sell tax > max");
        
        taxConfig.buyTaxBps = buyTaxBps;
        taxConfig.sellTaxBps = sellTaxBps;
        
        emit TaxUpdated(buyTaxBps, sellTaxBps);
    }
    
    function updateTaxCollector(address newCollector) external onlyOwner {
        require(newCollector != address(0), "Invalid address");
        
        taxConfig.taxCollector = newCollector;
        emit TaxCollectorUpdated(newCollector);
    }
    
    function setExcludedFromFees(address account, bool excluded) external onlyOwner {
        require(account != address(0), "Zero address");
        require(_excludedFromFees[account] != excluded, "Already set");
        
        _excludedFromFees[account] = excluded;
        emit ExcludedFromFees(account, excluded);
    }
    
    function isExcludedFromFees(address account) external view returns (bool) {
        return _excludedFromFees[account];
    }
    
    // ============ Limits Management ============
    
    function updateLimits(
        uint256 maxWalletAmount,
        uint256 maxTransactionAmount,
        uint256 minTransferDelay
    ) external onlyOwner {
        require(maxWalletAmount >= totalSupply() / 100, "Min 1% of supply");
        
        limitsConfig = LimitsConfig({
            maxWalletAmount: maxWalletAmount,
            maxTransactionAmount: maxTransactionAmount,
            minTransferDelay: minTransferDelay
        });
        emit LimitsUpdated(maxWalletAmount, maxTransactionAmount, minTransferDelay);
    }
    
    function setExcludedFromLimits(address account, bool excluded) external onlyOwner {
        require(account != address(0), "Zero address");
        require(excludedFromLimits[account] != excluded, "Already set");
        
        excludedFromLimits[account] = excluded;
        emit ExcludedFromLimits(account, excluded);
    }
    
    // ============ Pausable ============
    
    function pause() external onlyOwner {
        _pause();
    }
    
    function unpause() external onlyOwner {
        _unpause();
    }
    
    // ============ Funds Recovery ============
    
    function recoverFunds(address tokenAddress, uint256 amount) external onlyOwner nonReentrant {
        require(amount > 0, "Amount > 0");
        
        if (tokenAddress == address(0)) {
            // Recover ETH
            (bool success, ) = payable(owner()).call{value: amount}("");
            require(success, "ETH transfer failed");
        } else {
            // Recover ERC20 tokens
            IERC20 token = IERC20(tokenAddress);
            require(address(token) != address(this), "Cannot recover own token");
            
            uint256 balance = token.balanceOf(address(this));
            require(balance >= amount, "Insufficient balance");
            
            require(token.transfer(owner(), amount), "Transfer failed");
        }
        
        emit FundsRecovered(tokenAddress, owner(), amount);
    }
    
    // ============ View Functions ============
    
    function getLastTransferTime(address account) external view returns (uint256) {
        return _lastTransferTime[account];
    }
    
    // ============ Receive Function ============
    
    receive() external payable {
        revert("LuxuryXERC20: ETH not accepted");
    }
}
