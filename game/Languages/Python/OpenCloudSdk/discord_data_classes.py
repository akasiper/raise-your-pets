# models.py or data_classes.py
"""
Data classes for the Market Intervention System.
"""

import logging
from dataclasses import dataclass
from datetime import datetime
from typing import List

# Setup logging (though you might want to move this to a config file)
logging.basicConfig(level=logging.INFO)
logger = logging.getLogger(__name__)

"""
Discord-related data classes for the Market Intervention System.
"""

from dataclasses import dataclass


@dataclass
class DiscordAlertBot:
    """Alert bot for Discord notifications"""
    item_id: str
    message: str
    current_condition: float
    timestamp: float