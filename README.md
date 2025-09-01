# HN Who's Hiring Company Extractor

A Ruby script that automatically extracts startup companies from Hacker News "Who's Hiring" job posting threads and adds them to Attio CRM if they don't already exist.

## Features

- **Automated HN Parsing**: Fetches job posts from HN API using thread URLs
- **Smart Company Detection**: Extracts company names using multiple regex patterns
- **URL Discovery**: Finds company websites from job posts or via web search
- **Attio Integration**: Checks for existing companies and adds new ones automatically  
- **Comprehensive Logging**: Track progress and debug issues
- **Duplicate Prevention**: Avoids adding companies that already exist in Attio

## Prerequisites

- Ruby 2.7+
- Attio CRM account with API access
- Required environment variables:
  - `ATTIO_API_KEY`: Your Attio API key

## Installation

1. Clone this repository:
```bash
git clone https://github.com/YOUR_USERNAME/whos_hiring.git
cd whos_hiring
```

2. Ensure you have the required Attio tools in your system:
   - `~/.claude/custom_tools_src/find_attio_company.rb`
   - `~/.claude/custom_tools_src/validate_and_add_company.rb`

## Usage

### Basic Usage

```bash
ruby hn_company_extractor.rb "https://news.ycombinator.com/item?id=45093192"
```

### Debug Mode

```bash
ruby hn_company_extractor.rb --debug "https://news.ycombinator.com/item?id=45093192"
```

### Help

```bash
ruby hn_company_extractor.rb --help
```

## How It Works

1. **Extract HN Thread ID**: Parses the HN URL to get the thread ID
2. **Fetch Job Posts**: Uses HN Firebase API to get all comments/job posts
3. **Parse Companies**: Extracts company names and URLs using regex patterns
4. **Web Search**: For companies without URLs, searches via DuckDuckGo API
5. **Attio Check**: Verifies if company already exists in your Attio CRM
6. **Add to Attio**: Uses validation script to add new companies

## Company Detection Patterns

The script looks for these patterns in job posts:

- `Company Name - Role` or `Company Name: Role`
- `Company Name is hiring` or `Company Name hiring`
- URLs in format `https://company.com` or `www.company.com`
- Email domains as company indicators

## Output

The script provides:
- Real-time logging of companies found
- Summary of total companies processed
- List of new companies added to Attio  
- List of companies that already existed

## Example Output

```
Processing HN URL: https://news.ycombinator.com/item?id=45093192
Fetching job posts for item ID: 45093192
Found 99 job posts
Found company: Charge Robotics (https://www.chargerobotics.com)
Company Charge Robotics already exists in Attio
Found company: Uncountable (https://www.uncountable.com)
Adding new company Uncountable to Attio
Successfully added Uncountable to Attio

==================================================
SUMMARY
==================================================
Total companies found: 85
Companies added to Attio: 12
Companies already in Attio: 73
```

## Configuration

You can modify the extraction patterns in the `extract_company_name` and `extract_url` methods to improve company detection for your use case.

## Error Handling

- Invalid URLs are skipped with warnings
- Failed API calls are logged but don't stop processing
- Companies without extractable names are skipped
- Network timeouts are handled gracefully

## Contributing

1. Fork the repository
2. Create a feature branch
3. Make your changes
4. Add tests if applicable
5. Submit a pull request

## License

MIT License - see LICENSE file for details

## Troubleshooting

**"Could not find URL for company"**: The web search couldn't find a website. This is normal for some companies.

**"Failed to add company to Attio"**: Check your `ATTIO_API_KEY` and ensure the validation script is working.

**Rate limiting**: The script includes delays between API calls to avoid rate limits.