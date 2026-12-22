import { Router } from "express";
const router = Router();

// This file provides route evidence for the scanner. No application is executed.
router.post("/orders/query", async (request, response) => {
  const { customerId, month } = request.body;
  response.json({ department: "sales-east", customerId, month, items: [] });
});

router.post("/finance/profit/query", async (request, response) => {
  const { customerId, month } = request.body;
  response.json({ department: "sales-east", customerId, month, profit: "0.00" });
});

export default router;
